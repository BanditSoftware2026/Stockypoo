import Foundation
import CoreData

enum PortfolioPerformanceSnapshotError: Error, LocalizedError, Equatable {
    case missingPortfolioIdentity

    var errorDescription: String? {
        "The portfolio does not have a valid identity."
    }
}

struct PortfolioPerformancePoint: Identifiable {
    let date: Date
    let valueGBP: Decimal

    var id: Date { date }
}

struct PortfolioPerformanceReturn {
    let amountGBP: Decimal
    let percentage: Decimal
}

/// Combines portfolio snapshots without requiring every portfolio to have
/// a snapshot on exactly the same trading date.
struct PortfolioPerformanceAggregation {

    /// Calculates a Modified Dietz return, removing initial capital added
    /// after the selected period's baseline. The simulator currently supports
    /// initial portfolio capital but has no separate deposit/withdrawal ledger.
    func adjustedReturn(
        from baseline: PortfolioPerformancePoint,
        to current: PortfolioPerformancePoint,
        for portfolios: [Portfolio]
    ) -> PortfolioPerformanceReturn? {
        let periodDuration = current.date.timeIntervalSince(baseline.date)
        guard periodDuration > 0, baseline.valueGBP > .zero else { return nil }

        var contributions: Decimal = .zero
        var weightedContributions: Decimal = .zero

        for portfolio in portfolios where !portfolio.isArchived {
            // Match the portfolio's displayed inception date. Some existing
            // portfolios have no explicit startDate and use createdAt instead.
            let contributionDate: Date
            if let startDate = portfolio.startDate {
                contributionDate = UTCDateBoundary.localCalendarDayAsUTC(for: startDate)
            } else if let createdAt = portfolio.createdAt {
                contributionDate = UTCDateBoundary.localCalendarDayAsUTC(for: createdAt)
            } else {
                continue
            }
            guard contributionDate > baseline.date,
                  contributionDate <= current.date else {
                continue
            }

            let amount = (portfolio.startingCapitalGBP ?? .zero).decimalValue
            guard amount > .zero else { continue }

            let remainingTime = max(
                0,
                current.date.timeIntervalSince(contributionDate)
            )
            let weight = NSDecimalNumber(value: remainingTime / periodDuration)
                .decimalValue

            contributions += amount
            weightedContributions += amount * weight
        }

        let gain = current.valueGBP - baseline.valueGBP - contributions
        let investedCapital = baseline.valueGBP + weightedContributions
        guard investedCapital > .zero else { return nil }

        // Monetary gains are reported to the nearest penny. This also avoids
        // exposing sub-penny floating-point residue from stored NSNumber values.
        var roundedGain = Decimal.zero
        var unroundedGain = gain
        NSDecimalRound(&roundedGain, &unroundedGain, 2, .plain)

        return PortfolioPerformanceReturn(
            amountGBP: roundedGain,
            percentage: roundedGain / investedCapital * 100
        )
    }

    func points(
        for portfolios: [Portfolio],
        snapshots: [PortfolioPerformanceSnapshot]
    ) -> [PortfolioPerformancePoint] {
        struct SnapshotValue {
            let date: Date
            let createdAt: Date
            let valueGBP: Decimal?
            let isComplete: Bool
        }

        let activePortfolios = portfolios.filter { !$0.isArchived }
        let selectedIDs = Set(activePortfolios.map(\.objectID))
        var snapshotsByPortfolio: [NSManagedObjectID: [SnapshotValue]] = [:]
        var earliestSnapshotByPortfolio: [NSManagedObjectID: Date] = [:]
        var allDates = Set<Date>()

        // Read each Core Data relationship and snapshot value once, then work
        // with sorted value types rather than repeatedly faulting relationships.
        for snapshot in snapshots {
            guard let portfolioID = snapshot.portfolio?.objectID,
                  selectedIDs.contains(portfolioID),
                  let date = snapshot.snapshotDate ?? snapshot.createdAt else {
                continue
            }

            snapshotsByPortfolio[portfolioID, default: []].append(
                SnapshotValue(
                    date: date,
                    createdAt: snapshot.createdAt ?? date,
                    valueGBP: snapshot.totalPortfolioValueGBP?.decimalValue,
                    isComplete: snapshot.isValuationComplete
                )
            )
            earliestSnapshotByPortfolio[portfolioID] = min(
                earliestSnapshotByPortfolio[portfolioID] ?? date,
                date
            )
            allDates.insert(date)
        }

        for portfolioID in snapshotsByPortfolio.keys {
            // Stable ordering means the most recently written complete snapshot
            // wins when concurrent contexts have produced the same calendar date.
            snapshotsByPortfolio[portfolioID]?.sort {
                if $0.date != $1.date { return $0.date < $1.date }
                return $0.createdAt < $1.createdAt
            }
        }

        let inceptionDates = Dictionary(
            uniqueKeysWithValues: activePortfolios.map { portfolio in
                (
                    portfolio.objectID,
                    {
                        if let startDate = portfolio.startDate {
                            return UTCDateBoundary.localCalendarDayAsUTC(for: startDate)
                        }
                        if let createdAt = portfolio.createdAt {
                            return UTCDateBoundary.localCalendarDayAsUTC(for: createdAt)
                        }
                        if let earliestSnapshot = earliestSnapshotByPortfolio[portfolio.objectID] {
                            return UTCDateBoundary.startOfDay(for: earliestSnapshot)
                        }
                        return .distantFuture
                    }()
                )
            }
        )
        let openingValues = Dictionary(
            uniqueKeysWithValues: activePortfolios.map { portfolio in
                (portfolio.objectID, (portfolio.startingCapitalGBP ?? .zero).decimalValue)
            }
        )

        // A portfolio's starting capital is a genuine opening valuation.
        // Include it from inception so a first later market snapshot does not
        // make the entire portfolio appear as a sudden contribution.
        allDates.formUnion(inceptionDates.values.filter { $0 != .distantFuture })
        let dates = allDates.sorted()
        var snapshotIndexes = Dictionary(
            uniqueKeysWithValues: activePortfolios.map { ($0.objectID, 0) }
        )
        var latestValues: [NSManagedObjectID: SnapshotValue] = [:]
        var points: [PortfolioPerformancePoint] = []
        points.reserveCapacity(dates.count)

        for date in dates {
            var total: Decimal = .zero
            var hasPortfolioInScope = false
            var isComplete = true

            for portfolio in activePortfolios {
                let portfolioID = portfolio.objectID
                guard let inceptionDate = inceptionDates[portfolioID],
                      inceptionDate != .distantFuture,
                      inceptionDate <= date else {
                    continue
                }

                hasPortfolioInScope = true
                let portfolioSnapshots = snapshotsByPortfolio[portfolioID] ?? []
                var index = snapshotIndexes[portfolioID] ?? 0

                while index < portfolioSnapshots.count,
                      portfolioSnapshots[index].date <= date {
                    let candidate = portfolioSnapshots[index]
                    // An incomplete refresh (for example, a temporary provider
                    // outage) must not displace the last complete valuation.
                    if candidate.date >= inceptionDate,
                       candidate.isComplete,
                       candidate.valueGBP != nil {
                        latestValues[portfolioID] = candidate
                    }
                    index += 1
                }
                snapshotIndexes[portfolioID] = index

                if latestValues[portfolioID] == nil,
                   let openingValue = openingValues[portfolioID],
                   openingValue > .zero {
                    latestValues[portfolioID] = SnapshotValue(
                        date: inceptionDate,
                        createdAt: inceptionDate,
                        valueGBP: openingValue,
                        isComplete: true
                    )
                }

                guard let latest = latestValues[portfolioID],
                      latest.isComplete,
                      let value = latest.valueGBP else {
                    isComplete = false
                    break
                }
                total += value
            }

            if hasPortfolioInScope && isComplete {
                points.append(PortfolioPerformancePoint(date: date, valueGBP: total))
            }
        }

        return points
    }
}

/// Records one portfolio valuation per UTC calendar day.
/// Re-running on the same day updates the existing snapshot.
struct PortfolioPerformanceSnapshotService {

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private let valuationService = PortfolioMarketValuationService()

    func recordSnapshot(
        for portfolio: Portfolio,
        asOf date: Date,
        cashBalanceGBP cashBalanceOverride: Decimal? = nil,
        in context: NSManagedObjectContext
    ) throws -> PortfolioPerformanceSnapshot {

        guard portfolio.id != nil else {
            throw PortfolioPerformanceSnapshotError.missingPortfolioIdentity
        }

        let snapshotDate = utcStartOfDay(for: date)
        let valuation = try valuationService.calculate(
            for: portfolio,
            asOf: date,
            in: context
        )

        let request = NSFetchRequest<PortfolioPerformanceSnapshot>(
            entityName: "PortfolioPerformanceSnapshot"
        )
        request.predicate = NSPredicate(
            format: "portfolio == %@ AND snapshotDate == %@",
            portfolio,
            snapshotDate as NSDate
        )
        request.fetchLimit = 1

        let existingSnapshot = try context.fetch(request).first
        let snapshot = existingSnapshot ?? PortfolioPerformanceSnapshot(context: context)
        let isNewSnapshot = existingSnapshot == nil

        if snapshot.id == nil {
            snapshot.id = UUID()
        }

        let isComplete = !valuation.hasIncompleteValuation
        // A temporary missing price/FX response must not erase a previously
        // valid valuation for this day. Keep the last known complete snapshot.
        if !isComplete,
           snapshot.isValuationComplete,
           snapshot.totalPortfolioValueGBP != nil {
            return snapshot
        }

        #if DEBUG
        // Only detach a synthetic snapshot once a complete genuine valuation
        // has replaced it. An incomplete refresh must remain deletable as test data.
        if isComplete, let existingID = snapshot.id {
            let generatedIDsKey = "Stockypoo.Debug.GeneratedPerformanceSnapshotIDs"
            let generatedIDs = UserDefaults.standard.stringArray(forKey: generatedIDsKey) ?? []
            if generatedIDs.contains(existingID.uuidString) {
                snapshot.id = UUID()
                UserDefaults.standard.set(
                    generatedIDs.filter { $0 != existingID.uuidString },
                    forKey: generatedIDsKey
                )
            }
        }
        #endif

        let cashBalance = cashBalanceOverride
            ?? (portfolio.cashBalanceGBP ?? .zero).decimalValue
        let startingCapital = (portfolio.startingCapitalGBP ?? .zero).decimalValue
        let totalValue = isComplete
            ? cashBalance + valuation.totalMarketValueGBP
            : nil

        snapshot.portfolio = portfolio
        snapshot.snapshotDate = snapshotDate
        if isNewSnapshot { snapshot.createdAt = date }
        snapshot.cashBalanceGBP = NSDecimalNumber(decimal: cashBalance)
        snapshot.holdingsMarketValueGBP = NSDecimalNumber(
            decimal: valuation.totalMarketValueGBP
        )
        snapshot.holdingsCostBasisGBP = NSDecimalNumber(
            decimal: valuation.valuedCostBasisGBP
        )
        snapshot.unrealisedGainLossGBP = NSDecimalNumber(
            decimal: valuation.totalUnrealisedGainLossGBP
        )
        snapshot.startingCapitalGBP = NSDecimalNumber(decimal: startingCapital)
        snapshot.totalPortfolioValueGBP = totalValue.map {
            NSDecimalNumber(decimal: $0)
        }
        snapshot.totalReturnGBP = totalValue.map {
            NSDecimalNumber(decimal: $0 - startingCapital)
        }
        snapshot.totalReturnPercentage = totalValue.flatMap { value in
            guard startingCapital > .zero else { return nil }
            return NSDecimalNumber(
                decimal: (value - startingCapital) / startingCapital * 100
            )
        }
        snapshot.valuedHoldingCount = Int32(valuation.valuedHoldingCount)
        snapshot.stalePriceCount = Int32(valuation.staleHoldingCount)
        snapshot.missingPriceCount = Int32(valuation.missingPriceCount)
        snapshot.missingExchangeRateCount = Int32(
            valuation.missingExchangeRateCount
        )
        snapshot.isValuationComplete = isComplete

        return snapshot
    }

    /// Recalculates only the snapshots that already exist from the transaction
    /// date onward. It never creates missing days; ledger-changing code should
    /// call `repairSnapshots` instead.
    func rebuildSnapshots(
        for portfolio: Portfolio,
        from transactionDate: Date,
        using cashHistory: PortfolioCashHistoryService,
        in context: NSManagedObjectContext
    ) throws {
        let firstSnapshotDate = utcStartOfDay(for: transactionDate)
        let lastSnapshotDate = utcStartOfDay(for: Date())
        let request = NSFetchRequest<PortfolioPerformanceSnapshot>(
            entityName: "PortfolioPerformanceSnapshot"
        )
        request.predicate = NSPredicate(
            format: "portfolio == %@ AND snapshotDate >= %@ AND snapshotDate <= %@",
            portfolio,
            firstSnapshotDate as NSDate,
            lastSnapshotDate as NSDate
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "snapshotDate", ascending: true)
        ]

        for snapshot in try context.fetch(request) {
            guard let snapshotDate = snapshot.snapshotDate else { continue }
            let endOfDay = utcEndOfDay(for: snapshotDate)
            let cash = try cashHistory.cashBalance(
                for: portfolio,
                asOf: endOfDay,
                in: context
            )
            _ = try recordSnapshot(
                for: portfolio,
                asOf: endOfDay,
                cashBalanceGBP: cash,
                in: context
            )
        }
    }


    /// Single entry point for repairing performance history after a ledger
    /// change dated `changeDate` (backdated trade, dividend, split, CGT or tax
    /// rule change). Unlike `rebuildSnapshots`, which only refreshes snapshots
    /// that already exist, this also creates any missing daily snapshots from
    /// `changeDate` onward using stored prices, trades and dividend dates, so
    /// the performance graph cannot jump across an unrepaired gap.
    @discardableResult
    func repairSnapshots(
        for portfolio: Portfolio,
        from changeDate: Date,
        using cashHistory: PortfolioCashHistoryService,
        in context: NSManagedObjectContext
    ) throws -> Int {
        try backfillMissingSnapshots(
            for: portfolio,
            asOf: Date(),
            from: changeDate,
            using: cashHistory,
            in: context
        )
    }


    /// Rebuilds genuine daily valuations from the portfolio's stored market-price
    /// history, including existing complete snapshots. This repairs stale or
    /// incorrect stored values using dated trade and dividend ledgers.
    @discardableResult
    func backfillMissingSnapshots(
        for portfolio: Portfolio,
        asOf date: Date,
        from repairStart: Date? = nil,
        using cashHistory: PortfolioCashHistoryService,
        in context: NSManagedObjectContext
    ) throws -> Int {
        guard portfolio.id != nil else {
            throw PortfolioPerformanceSnapshotError.missingPortfolioIdentity
        }

        let portfolioFirstDay: Date
        if let startDate = portfolio.startDate {
            portfolioFirstDay = UTCDateBoundary.localCalendarDayAsUTC(for: startDate)
        } else if let createdAt = portfolio.createdAt {
            portfolioFirstDay = UTCDateBoundary.localCalendarDayAsUTC(for: createdAt)
        } else {
            portfolioFirstDay = utcStartOfDay(for: date)
        }
        // A targeted repair only touches dates from the change onward.
        let firstDay = repairStart.map { max(portfolioFirstDay, utcStartOfDay(for: $0)) }
            ?? portfolioFirstDay
        let lastDay = utcStartOfDay(for: date)
        guard firstDay <= lastDay else { return 0 }

        let tradeRequest = NSFetchRequest<TradeTransaction>(entityName: "TradeTransaction")
        tradeRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND statusRawValue == %@",
            portfolio,
            TransactionStatus.completed.rawValue
        )
        let trades = try context.fetch(tradeRequest)

        let holdingRequest = NSFetchRequest<Holding>(entityName: "Holding")
        holdingRequest.predicate = NSPredicate(format: "portfolio == %@", portfolio)
        let holdings = try context.fetch(holdingRequest)

        var stocksByID: [NSManagedObjectID: Stock] = [:]
        for stock in trades.compactMap(\.stock) + holdings.compactMap(\.stock) {
            stocksByID[stock.objectID] = stock
        }

        var valuationDates: Set<Date> = [firstDay, lastDay]
        for trade in trades {
            if let executedAt = trade.executedAt {
                let day = utcStartOfDay(for: executedAt)
                if day >= firstDay && day <= lastDay {
                    valuationDates.insert(day)
                }
            }
        }

        let dividendRequest = NSFetchRequest<DividendRecord>(entityName: "DividendRecord")
        dividendRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND paymentDate >= %@ AND paymentDate < %@",
            portfolio,
            firstDay as NSDate,
            UTCDateBoundary.endExclusive(for: lastDay) as NSDate
        )
        for dividend in try context.fetch(dividendRequest) {
            if let paymentDate = dividend.paymentDate {
                valuationDates.insert(utcStartOfDay(for: paymentDate))
            }
        }

        if !stocksByID.isEmpty {
            let priceRequest = NSFetchRequest<DailyPriceBar>(entityName: "DailyPriceBar")
            priceRequest.predicate = NSPredicate(
                format: "stock IN %@ AND tradingDate >= %@ AND tradingDate < %@ AND closePrice > 0",
                Array(stocksByID.values),
                firstDay as NSDate,
                UTCDateBoundary.endExclusive(for: lastDay) as NSDate
            )
            for priceBar in try context.fetch(priceRequest) {
                if let tradingDate = priceBar.tradingDate {
                    valuationDates.insert(utcStartOfDay(for: tradingDate))
                }
            }
        }

        let existingRequest = NSFetchRequest<PortfolioPerformanceSnapshot>(
            entityName: "PortfolioPerformanceSnapshot"
        )
        existingRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND snapshotDate >= %@ AND snapshotDate <= %@",
            portfolio,
            firstDay as NSDate,
            lastDay as NSDate
        )
        let existingSnapshots = try context.fetch(existingRequest)
        var existingByDate: [Date: PortfolioPerformanceSnapshot] = [:]
        for snapshot in existingSnapshots {
            if let snapshotDate = snapshot.snapshotDate {
                let day = utcStartOfDay(for: snapshotDate)
                existingByDate[day] = snapshot
                // Include stored dates even when the corresponding price bar
                // is no longer in the candidate set. They must be revalidated.
                valuationDates.insert(day)
            }
        }

        var createdOrUpdatedCount = 0
        for snapshotDate in valuationDates.sorted() {
            let existing = existingByDate[snapshotDate]
            let previousCash = existing?.cashBalanceGBP?.decimalValue
            let previousMarketValue = existing?.holdingsMarketValueGBP?.decimalValue
            let previousCostBasis = existing?.holdingsCostBasisGBP?.decimalValue
            let previousTotalValue = existing?.totalPortfolioValueGBP?.decimalValue
            let previousReturn = existing?.totalReturnGBP?.decimalValue
            let previousReturnPercentage = existing?.totalReturnPercentage?.decimalValue
            let previousComplete = existing?.isValuationComplete
            let previousValuedCount = existing?.valuedHoldingCount
            let previousStaleCount = existing?.stalePriceCount
            let previousMissingPriceCount = existing?.missingPriceCount
            let previousMissingRateCount = existing?.missingExchangeRateCount

            let endOfDay = utcEndOfDay(for: snapshotDate)
            let cash = try cashHistory.cashBalance(
                for: portfolio,
                asOf: endOfDay,
                in: context
            )
            let refreshed = try recordSnapshot(
                for: portfolio,
                asOf: endOfDay,
                cashBalanceGBP: cash,
                in: context
            )

            let hasChanged = existing == nil
                || previousCash != refreshed.cashBalanceGBP?.decimalValue
                || previousMarketValue != refreshed.holdingsMarketValueGBP?.decimalValue
                || previousCostBasis != refreshed.holdingsCostBasisGBP?.decimalValue
                || previousTotalValue != refreshed.totalPortfolioValueGBP?.decimalValue
                || previousReturn != refreshed.totalReturnGBP?.decimalValue
                || previousReturnPercentage != refreshed.totalReturnPercentage?.decimalValue
                || previousComplete != refreshed.isValuationComplete
                || previousValuedCount != refreshed.valuedHoldingCount
                || previousStaleCount != refreshed.stalePriceCount
                || previousMissingPriceCount != refreshed.missingPriceCount
                || previousMissingRateCount != refreshed.missingExchangeRateCount

            if hasChanged {
                createdOrUpdatedCount += 1
            }
        }

        return createdOrUpdatedCount
    }

    /// Records a daily snapshot for each supplied portfolio.
    /// The caller is responsible for saving the context.
    func recordSnapshots(
        for portfolios: [Portfolio],
        asOf date: Date,
        in context: NSManagedObjectContext
    ) throws -> [PortfolioPerformanceSnapshot] {
        try portfolios.map { portfolio in
            try recordSnapshot(for: portfolio, asOf: date, in: context)
        }
    }

    private func utcEndOfDay(for date: Date) -> Date {
        let start = Self.utcCalendar.startOfDay(for: date)
        return Self.utcCalendar.date(byAdding: .day, value: 1, to: start)!
            .addingTimeInterval(-1)
    }

    private func utcStartOfDay(for date: Date) -> Date {
        Self.utcCalendar.startOfDay(for: date)
    }
}
