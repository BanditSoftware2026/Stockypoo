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
            guard
                let contributionDate = portfolio.startDate ?? portfolio.createdAt,
                contributionDate > baseline.date,
                contributionDate <= current.date
            else {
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
        let activePortfolios = portfolios.filter { !$0.isArchived }
        let selectedIDs = Set(activePortfolios.map(\.objectID))
        let relevantSnapshots = snapshots.filter {
            guard let portfolio = $0.portfolio else { return false }
            return selectedIDs.contains(portfolio.objectID)
        }

        let entries = relevantSnapshots.compactMap {
            snapshot -> (NSManagedObjectID, PortfolioPerformanceSnapshot)? in
            guard let portfolioID = snapshot.portfolio?.objectID else { return nil }
            return (portfolioID, snapshot)
        }
        let snapshotsByPortfolio = Dictionary(
            grouping: entries,
            by: { $0.0 }
        ).mapValues { $0.map { $0.1 } }

        let dates = Set(relevantSnapshots.compactMap { $0.snapshotDate ?? $0.createdAt })
            .sorted()

        return dates.compactMap { date in
            // A portfolio belongs in the combined valuation from its actual
            // inception date, not merely from the date its first snapshot
            // happened to be recorded. Otherwise its entire value appears as
            // a misleading jump when its first snapshot finally exists.
            let portfoliosInScope = activePortfolios.filter { portfolio in
                let inceptionDate = portfolio.startDate ?? portfolio.createdAt
                    ?? snapshotsByPortfolio[portfolio.objectID]?
                        .compactMap { $0.snapshotDate ?? $0.createdAt }.min()
                    ?? .distantFuture
                return inceptionDate <= date
            }
            guard !portfoliosInScope.isEmpty else { return nil }

            var total: Decimal = .zero
            for portfolio in portfoliosInScope {
                guard
                    let portfolioSnapshots = snapshotsByPortfolio[portfolio.objectID],
                    let snapshot = portfolioSnapshots
                        .filter({ ($0.snapshotDate ?? $0.createdAt ?? .distantPast) <= date })
                        .max(by: {
                            ($0.snapshotDate ?? $0.createdAt ?? .distantPast)
                                < ($1.snapshotDate ?? $1.createdAt ?? .distantPast)
                        }),
                    snapshot.isValuationComplete,
                    let value = snapshot.totalPortfolioValueGBP
                else {
                    // Never plot a combined value that silently omits a portfolio.
                    return nil
                }
                total += value.decimalValue
            }

            return PortfolioPerformancePoint(date: date, valueGBP: total)
        }
    }
}

/// Records one portfolio valuation per UTC calendar day.
/// Re-running on the same day updates the existing snapshot.
struct PortfolioPerformanceSnapshotService {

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

        let snapshot = try context.fetch(request).first
            ?? PortfolioPerformanceSnapshot(context: context)

        if snapshot.id == nil {
            snapshot.id = UUID()
        }

        let cashBalance = cashBalanceOverride
            ?? (portfolio.cashBalanceGBP ?? .zero).decimalValue
        let startingCapital = (portfolio.startingCapitalGBP ?? .zero).decimalValue
        let isComplete = !valuation.hasIncompleteValuation
        let totalValue = isComplete
            ? cashBalance + valuation.totalMarketValueGBP
            : nil

        snapshot.portfolio = portfolio
        snapshot.snapshotDate = snapshotDate
        snapshot.createdAt = date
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

    /// Recalculates existing snapshots from the transaction date onward.
    /// The snapshot service's existing historical valuation replays holdings and splits.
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


    /// Rebuilds genuine daily valuations from the portfolio's stored market-price
    /// history, including existing complete snapshots. This repairs stale or
    /// incorrect stored values using dated trade and dividend ledgers.
    @discardableResult
    func backfillMissingSnapshots(
        for portfolio: Portfolio,
        asOf date: Date,
        using cashHistory: PortfolioCashHistoryService,
        in context: NSManagedObjectContext
    ) throws -> Int {
        guard portfolio.id != nil else {
            throw PortfolioPerformanceSnapshotError.missingPortfolioIdentity
        }

        let startDate = portfolio.startDate ?? portfolio.createdAt ?? date
        let firstDay = utcStartOfDay(for: startDate)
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
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1, to: start)!
            .addingTimeInterval(-1)
    }

    private func utcStartOfDay(for date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.startOfDay(for: date)
    }
}
