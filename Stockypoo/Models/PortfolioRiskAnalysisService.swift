import Foundation
import CoreData

enum PortfolioRiskPeriod: String, CaseIterable, Identifiable {
    case oneMonth = "1M"
    case threeMonths = "3M"
    case sixMonths = "6M"
    case oneYear = "1Y"
    case threeYears = "3Y"
    case fiveYears = "5Y"
    case all = "All"

    var id: String { rawValue }

    func startDate(asOf date: Date) -> Date? {
        guard self != .all else { return nil }
        let components: DateComponents
        switch self {
        case .oneMonth: components = DateComponents(month: -1)
        case .threeMonths: components = DateComponents(month: -3)
        case .sixMonths: components = DateComponents(month: -6)
        case .oneYear: components = DateComponents(year: -1)
        case .threeYears: components = DateComponents(year: -3)
        case .fiveYears: components = DateComponents(year: -5)
        case .all: return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(byAdding: components, to: date)
    }
}

struct PortfolioRiskValuePoint {
    let date: Date
    let valueGBP: Decimal
}

struct PortfolioRiskReturnObservation {
    let date: Date
    let dailyReturn: Double
    let startingValueGBP: Double
}

struct PortfolioRiskDrawdownPoint: Identifiable {
    let date: Date
    let percentage: Double
    var id: Date { date }
}

struct PortfolioRiskMetrics {
    let annualisedVolatilityPercent: Double
    let maximumDrawdownPercent: Double
    let currentDrawdownPercent: Double
    let maximumDrawdownDate: Date
    let observationCount: Int
    let drawdownSeries: [PortfolioRiskDrawdownPoint]
}

struct PortfolioRiskCalculator {

    /// Uses only dates on which at least one held investment has a stored
    /// market-price bar. This avoids treating repeated weekend valuations as
    /// zero-return trading sessions and understating annualised volatility.
    /// A missing trading-day valuation is skipped rather than treated as a one-day return.
    func dailyReturns(
        from points: [PortfolioRiskValuePoint],
        tradingDates: Set<Date>
    ) -> [PortfolioRiskReturnObservation] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        // Normalise the trading calendar once. This avoids a linear scan and
        // calendar conversion for every snapshot.
        let tradingDays = Set(tradingDates.map { calendar.startOfDay(for: $0) })

        // Keep the original timestamp so duplicate-day selection compares the
        // actual snapshot times rather than two normalised midnight values.
        let latestByDay = points.reduce(into: [Date: PortfolioRiskValuePoint]()) { result, point in
            let day = calendar.startOfDay(for: point.date)
            guard tradingDays.contains(day) else { return }
            if let existing = result[day], existing.date > point.date { return }
            result[day] = point
        }
        let ordered = latestByDay.values.sorted { $0.date < $1.date }
        guard ordered.count > 1 else { return [] }

        let tradingDayIndexes = tradingDays
            .sorted()
            .enumerated()
            .reduce(into: [Date: Int]()) { $0[$1.element] = $1.offset }

        var observations: [PortfolioRiskReturnObservation] = []
        var previous = ordered[0]

        for current in ordered.dropFirst() {
            let currentDay = calendar.startOfDay(for: current.date)
            let previousDay = calendar.startOfDay(for: previous.date)
            let isAdjacentTradingDay: Bool
            if let previousIndex = tradingDayIndexes[previousDay],
               let currentIndex = tradingDayIndexes[currentDay] {
                isAdjacentTradingDay = currentIndex == previousIndex + 1
            } else {
                isAdjacentTradingDay = false
            }

            guard isAdjacentTradingDay,
                  previous.valueGBP > .zero,
                  current.valueGBP >= .zero else {
                previous = current
                continue
            }

            let ratio = NSDecimalNumber(
                decimal: current.valueGBP / previous.valueGBP
            ).doubleValue
            let dailyReturn = ratio - 1
            if dailyReturn.isFinite && dailyReturn >= -1 {
                observations.append(
                    PortfolioRiskReturnObservation(
                        date: currentDay,
                        dailyReturn: dailyReturn,
                        startingValueGBP: NSDecimalNumber(
                            decimal: previous.valueGBP
                        ).doubleValue
                    )
                )
            }
            previous = current
        }
        return observations
    }

    func calculate(
        returns: [PortfolioRiskReturnObservation],
        valuationPoints: [PortfolioRiskValuePoint]? = nil
    ) -> PortfolioRiskMetrics? {
        let observations = returns.sorted { $0.date < $1.date }
            .filter { $0.dailyReturn.isFinite && $0.dailyReturn >= -1 }
        // A 20-session minimum avoids presenting a very noisy estimate as meaningful.
        guard observations.count >= 20 else { return nil }

        let values = observations.map(\.dailyReturn)
        let mean = values.reduce(0, +) / Double(values.count)
        let squaredDeviationTotal = values.reduce(0.0) {
            $0 + pow($1 - mean, 2)
        }
        let sampleVariance = squaredDeviationTotal / Double(values.count - 1)
        let annualisedVolatility = sqrt(sampleVariance) * sqrt(252) * 100

        var maximumDrawdown = 0.0
        var maximumDrawdownDate = observations[0].date
        var currentDrawdown = 0.0
        var drawdownSeries: [PortfolioRiskDrawdownPoint] = []

        if let valuationPoints, !valuationPoints.isEmpty {
            // Drawdown uses successive actual valuations, not the filtered
            // adjacent-day return series. A gap therefore cannot hide a loss.
            let orderedPoints = valuationPoints.sorted { $0.date < $1.date }
            var peakValue = orderedPoints[0].valueGBP
            drawdownSeries.reserveCapacity(orderedPoints.count)
            for point in orderedPoints where point.valueGBP >= .zero {
                peakValue = max(peakValue, point.valueGBP)
                let drawdown = peakValue > .zero
                    ? (NSDecimalNumber(decimal: point.valueGBP / peakValue).doubleValue - 1) * 100
                    : 0
                currentDrawdown = drawdown
                if drawdown < maximumDrawdown {
                    maximumDrawdown = drawdown
                    maximumDrawdownDate = point.date
                }
                drawdownSeries.append(
                    PortfolioRiskDrawdownPoint(date: point.date, percentage: drawdown)
                )
            }
        } else {
            var indexValue = 100.0
            var peakValue = 100.0
            drawdownSeries.reserveCapacity(observations.count)
            for observation in observations {
                indexValue *= (1 + observation.dailyReturn)
                peakValue = max(peakValue, indexValue)
                let drawdown = (indexValue / peakValue - 1) * 100
                currentDrawdown = drawdown
                if drawdown < maximumDrawdown {
                    maximumDrawdown = drawdown
                    maximumDrawdownDate = observation.date
                }
                drawdownSeries.append(
                    PortfolioRiskDrawdownPoint(date: observation.date, percentage: drawdown)
                )
            }
        }

        return PortfolioRiskMetrics(
            annualisedVolatilityPercent: annualisedVolatility,
            maximumDrawdownPercent: maximumDrawdown,
            currentDrawdownPercent: currentDrawdown,
            maximumDrawdownDate: maximumDrawdownDate,
            observationCount: observations.count,
            drawdownSeries: drawdownSeries
        )
    }
}

struct PortfolioRiskHoldingExposure: Identifiable {
    let stockID: UUID
    let symbol: String
    let companyName: String
    let countryCode: String
    let assetType: String
    let valueGBP: Decimal
    var weightPercent: Double = 0

    var id: UUID { stockID }
}

struct PortfolioRiskAllocation: Identifiable {
    let label: String
    let valueGBP: Decimal
    let weightPercent: Double
    var id: String { label }
}

struct PortfolioRiskConcentration {
    let holdings: [PortfolioRiskHoldingExposure]
    let countryAllocations: [PortfolioRiskAllocation]
    let cashGBP: Decimal
    let totalValueGBP: Decimal
    let largestHoldingPercent: Double
    let topFiveHoldingsPercent: Double
    let unpricedHoldingCount: Int
    let stalePriceCount: Int

    var hasIncompleteValuation: Bool {
        unpricedHoldingCount > 0
    }
}

struct PortfolioRiskConcentrationCalculator {

    func calculate(
        holdings: [PortfolioRiskHoldingExposure],
        cashGBP: Decimal,
        unpricedHoldingCount: Int,
        stalePriceCount: Int
    ) -> PortfolioRiskConcentration {
        let positiveHoldings = holdings.filter { $0.valueGBP > .zero }
        let totalInvested = positiveHoldings.reduce(Decimal.zero) {
            $0 + $1.valueGBP
        }
        let totalValue = totalInvested + max(Decimal.zero, cashGBP)

        let weightedHoldings = positiveHoldings
            .map { holding -> PortfolioRiskHoldingExposure in
                var result = holding
                result.weightPercent = totalValue > .zero
                    ? NSDecimalNumber(decimal: holding.valueGBP / totalValue * 100).doubleValue
                    : 0
                return result
            }
            .sorted { $0.valueGBP > $1.valueGBP }

        let countryGroups = Dictionary(grouping: positiveHoldings) {
            $0.countryCode.isEmpty ? "Unknown" : $0.countryCode.uppercased()
        }
        let countryAllocations = countryGroups.map { country, items in
            let value = items.reduce(Decimal.zero) { $0 + $1.valueGBP }
            return PortfolioRiskAllocation(
                label: country,
                valueGBP: value,
                weightPercent: totalValue > .zero
                    ? NSDecimalNumber(decimal: value / totalValue * 100).doubleValue
                    : 0
            )
        }
        .sorted { $0.valueGBP > $1.valueGBP }

        let topFiveValue = weightedHoldings.prefix(5).reduce(Decimal.zero) {
            $0 + $1.valueGBP
        }
        let largestValue = weightedHoldings.first?.valueGBP ?? .zero

        return PortfolioRiskConcentration(
            holdings: weightedHoldings,
            countryAllocations: countryAllocations,
            cashGBP: max(Decimal.zero, cashGBP),
            totalValueGBP: totalValue,
            largestHoldingPercent: totalValue > .zero
                ? NSDecimalNumber(decimal: largestValue / totalValue * 100).doubleValue
                : 0,
            topFiveHoldingsPercent: totalValue > .zero
                ? NSDecimalNumber(decimal: topFiveValue / totalValue * 100).doubleValue
                : 0,
            unpricedHoldingCount: max(0, unpricedHoldingCount),
            stalePriceCount: max(0, stalePriceCount)
        )
    }
}

struct PortfolioRiskAnalysisReport {
    let metrics: PortfolioRiskMetrics?
    let concentration: PortfolioRiskConcentration
    let includedPortfolioCount: Int
    let selectedPortfolioID: UUID?
    let period: PortfolioRiskPeriod
    let periodStartDate: Date?
    let returnObservationCount: Int
}

struct PortfolioRiskAnalysisService {

    private let riskCalculator = PortfolioRiskCalculator()
    private let concentrationCalculator = PortfolioRiskConcentrationCalculator()
    private let valuationService = PortfolioMarketValuationService()

    private func utcCalendarStartOfDay(_ date: Date) -> Date {
        UTCDateBoundary.startOfDay(for: date)
    }

    private func latestValuationPointPerUTCDay(
        from points: [PortfolioRiskValuePoint]
    ) -> [PortfolioRiskValuePoint] {
        var latestByDay: [Date: PortfolioRiskValuePoint] = [:]
        for point in points {
            let day = UTCDateBoundary.startOfDay(for: point.date)
            if let existing = latestByDay[day], existing.date > point.date {
                continue
            }
            latestByDay[day] = point
        }
        return latestByDay.values.sorted { $0.date < $1.date }
    }

    /// Runs Core Data fetches and risk calculations on a private context so
    /// refreshing the dashboard does not block SwiftUI's main thread.
    func analyseAsync(
        portfolioObjectIDs: [NSManagedObjectID],
        selectedPortfolioID: UUID?,
        period: PortfolioRiskPeriod,
        asOf date: Date = Date(),
        persistentStoreCoordinator: NSPersistentStoreCoordinator
    ) async throws -> PortfolioRiskAnalysisReport {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<PortfolioRiskAnalysisReport, Error>) in
            let backgroundContext = NSManagedObjectContext(
                concurrencyType: .privateQueueConcurrencyType
            )
            backgroundContext.persistentStoreCoordinator = persistentStoreCoordinator
            backgroundContext.perform {
                do {
                    let portfolios = try portfolioObjectIDs.compactMap { objectID -> Portfolio? in
                        guard let object = try? backgroundContext.existingObject(with: objectID) else {
                            return nil
                        }
                        return object as? Portfolio
                    }
                    let report = try self.analyse(
                        portfolios: portfolios,
                        selectedPortfolioID: selectedPortfolioID,
                        period: period,
                        asOf: date,
                        in: backgroundContext
                    )
                    continuation.resume(returning: report)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func analyse(
        portfolios: [Portfolio],
        selectedPortfolioID: UUID?,
        period: PortfolioRiskPeriod,
        asOf date: Date = Date(),
        in context: NSManagedObjectContext
    ) throws -> PortfolioRiskAnalysisReport {
        let activePortfolios = portfolios.filter { !$0.isArchived }
        let selectedPortfolios = activePortfolios.filter { portfolio in
            guard let selectedPortfolioID else { return true }
            return portfolio.id == selectedPortfolioID
        }
        let periodStart = period.startDate(asOf: date).map {
            utcCalendarStartOfDay($0)
        }

        var holdingsByPortfolio: [[Holding]] = []
        for portfolio in selectedPortfolios {
            let request = NSFetchRequest<Holding>(entityName: "Holding")
            request.predicate = NSPredicate(format: "portfolio == %@", portfolio)
            holdingsByPortfolio.append(try context.fetch(request))
        }
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let currentHoldingStocks = holdingsByPortfolio.flatMap { $0.compactMap(\.stock) }
        let tradeRequest = NSFetchRequest<TradeTransaction>(entityName: "TradeTransaction")
        var tradePredicates = [
            NSPredicate(
                format: "portfolio IN %@ AND statusRawValue == %@ AND executedAt < %@",
                selectedPortfolios,
                TransactionStatus.completed.rawValue,
                UTCDateBoundary.endExclusive(for: date) as NSDate
            )
        ]
        if let periodStart {
            let historyStart = utcCalendar.date(byAdding: .day, value: -7, to: periodStart)
                ?? periodStart
            tradePredicates.append(
                NSPredicate(format: "executedAt >= %@", historyStart as NSDate)
            )
        }
        tradeRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: tradePredicates)
        let historicalTradeStocks = try context.fetch(tradeRequest).compactMap(\.stock)
        var stocksByID: [UUID: Stock] = [:]
        for stock in currentHoldingStocks + historicalTradeStocks {
            if let stockID = stock.id { stocksByID[stockID] = stock }
        }
        let heldStocks = Array(stocksByID.values)
        let snapshotRequest = NSFetchRequest<PortfolioPerformanceSnapshot>(
            entityName: "PortfolioPerformanceSnapshot"
        )
        let snapshotStart = periodStart.map {
            utcCalendar.date(byAdding: .day, value: -7, to: $0) ?? $0
        } ?? .distantPast
        snapshotRequest.predicate = NSPredicate(
            format: "portfolio IN %@ AND snapshotDate >= %@ AND snapshotDate < %@",
            selectedPortfolios,
            snapshotStart as NSDate,
            UTCDateBoundary.endExclusive(for: date) as NSDate
        )
        snapshotRequest.sortDescriptors = [
            NSSortDescriptor(key: "snapshotDate", ascending: true),
            NSSortDescriptor(key: "createdAt", ascending: true)
        ]
        snapshotRequest.relationshipKeyPathsForPrefetching = ["portfolio"]
        let snapshots = try context.fetch(snapshotRequest)
        let earliestSnapshotDate = snapshots
            .compactMap(\.snapshotDate)
            .min()
        let earliestRelevantDate = periodStart
            ?? earliestSnapshotDate
            ?? selectedPortfolios.compactMap { $0.startDate ?? $0.createdAt }.min()
            ?? date
        let priceHistoryStart = utcCalendar.date(
            byAdding: .day,
            value: -7,
            to: earliestRelevantDate
        ) ?? earliestRelevantDate

        var tradingDates = Set<Date>()
        if !heldStocks.isEmpty {
            let priceRequest = NSFetchRequest<NSDictionary>(entityName: "DailyPriceBar")
            priceRequest.predicate = NSPredicate(
                format: "stock IN %@ AND tradingDate >= %@ AND tradingDate < %@",
                heldStocks,
                priceHistoryStart as NSDate,
                UTCDateBoundary.endExclusive(for: date) as NSDate
            )
            priceRequest.resultType = .dictionaryResultType
            priceRequest.returnsDistinctResults = true
            if let tradingDateProperty = NSEntityDescription.entity(
                forEntityName: "DailyPriceBar",
                in: context
            )?.propertiesByName["tradingDate"] {
                priceRequest.propertiesToFetch = [tradingDateProperty]
            } else {
                throw NSError(
                    domain: "PortfolioRiskAnalysisService",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Daily price trading-date attribute is unavailable."]
                )
            }
            let rows = try context.fetch(priceRequest)
            tradingDates = Set(
                rows.compactMap { $0["tradingDate"] as? Date }
                    .map { UTCDateBoundary.startOfDay(for: $0) }
            )
        }

        var returnsByPortfolio: [[PortfolioRiskReturnObservation]] = []
        var valuationPointsByPortfolio: [[PortfolioRiskValuePoint]] = []
        for portfolio in selectedPortfolios {
            let points = snapshots.compactMap { snapshot -> PortfolioRiskValuePoint? in
                guard snapshot.portfolio?.objectID == portfolio.objectID,
                      snapshot.isValuationComplete,
                      let snapshotDate = snapshot.snapshotDate,
                      snapshotDate <= date,
                      let value = snapshot.totalPortfolioValueGBP?.decimalValue,
                      value > .zero else {
                    return nil
                }
                return PortfolioRiskValuePoint(date: snapshotDate, valueGBP: value)
            }
            let latestPoints = latestValuationPointPerUTCDay(from: points)
            let inPeriodPoints = latestPoints.filter {
                guard let periodStart else { return true }
                return $0.date >= periodStart
            }
            valuationPointsByPortfolio.append(inPeriodPoints)
            let returns = riskCalculator.dailyReturns(
                from: latestPoints,
                tradingDates: tradingDates
            ).filter {
                guard let periodStart else { return true }
                return $0.date >= periodStart
            }
            returnsByPortfolio.append(returns)
        }

        let selectedReturns: [PortfolioRiskReturnObservation]
        let selectedValuationPoints: [PortfolioRiskValuePoint]
        if selectedPortfolioID != nil {
            selectedReturns = returnsByPortfolio.first ?? []
            selectedValuationPoints = valuationPointsByPortfolio.first ?? []
        } else {
            struct WeightedReturn {
                var weightedReturnTotal = 0.0
                var startingCapitalTotal = 0.0
            }
            var returnsByDate: [Date: WeightedReturn] = [:]
            var returnCountsByDate: [Date: Int] = [:]
            for portfolioReturns in returnsByPortfolio {
                for observation in portfolioReturns {
                    let day = UTCDateBoundary.startOfDay(for: observation.date)
                    var aggregate = returnsByDate[day] ?? WeightedReturn()
                    aggregate.weightedReturnTotal +=
                        observation.dailyReturn * observation.startingValueGBP
                    aggregate.startingCapitalTotal += observation.startingValueGBP
                    returnsByDate[day] = aggregate
                    returnCountsByDate[day, default: 0] += 1
                }
            }
            selectedReturns = returnsByDate.compactMap { date, aggregate in
                let expectedPortfolioCount = selectedPortfolios.filter { portfolio in
                    let inceptionDate: Date
                    if let startDate = portfolio.startDate {
                        inceptionDate = UTCDateBoundary.localCalendarDayAsUTC(for: startDate)
                    } else if let createdAt = portfolio.createdAt {
                        inceptionDate = UTCDateBoundary.startOfDay(for: createdAt)
                    } else {
                        return true
                    }
                    return inceptionDate < UTCDateBoundary.startOfDay(for: date)
                }.count

                // Do not publish a combined return for a date when an existing
                // portfolio lacks a complete observation. Newly created
                // portfolios are excluded until their first baseline exists.
                guard expectedPortfolioCount > 0,
                      returnCountsByDate[date] == expectedPortfolioCount,
                      aggregate.startingCapitalTotal > 0 else {
                    return nil
                }
                return PortfolioRiskReturnObservation(
                    date: date,
                    dailyReturn: aggregate.weightedReturnTotal
                        / aggregate.startingCapitalTotal,
                    startingValueGBP: aggregate.startingCapitalTotal
                )
            }
            .sorted { $0.date < $1.date }

            var valuesByDate: [Date: [UUID: Decimal]] = [:]
            for (index, portfolioPoints) in valuationPointsByPortfolio.enumerated() {
                guard let portfolioID = selectedPortfolios[index].id else { continue }
                for point in portfolioPoints {
                    let day = UTCDateBoundary.startOfDay(for: point.date)
                    valuesByDate[day, default: [:]][portfolioID] = point.valueGBP
                }
            }
            selectedValuationPoints = valuesByDate.compactMap { day, values in
                let expectedPortfolioCount = selectedPortfolios.filter { portfolio in
                    let inceptionDate = portfolio.startDate
                        ?? portfolio.createdAt
                        ?? .distantPast
                    return UTCDateBoundary.startOfDay(for: inceptionDate) < day
                }.count
                guard expectedPortfolioCount > 0,
                      values.count == expectedPortfolioCount else { return nil }
                let total = values.values.reduce(Decimal.zero, +)
                return PortfolioRiskValuePoint(date: day, valueGBP: total)
            }.sorted { $0.date < $1.date }
        }

        var exposuresByStock: [UUID: PortfolioRiskHoldingExposure] = [:]
        var cashTotal: Decimal = .zero
        var unpricedCount = 0
        var staleCount = 0

        for (index, portfolio) in selectedPortfolios.enumerated() {
            cashTotal += (portfolio.cashBalanceGBP ?? .zero).decimalValue
            let valuation = try valuationService.calculate(
                for: portfolio,
                asOf: date,
                in: context
            )
            unpricedCount += valuation.missingPriceCount
                + valuation.missingExchangeRateCount
                + valuation.skippedHoldingCount
            staleCount += valuation.staleHoldingCount

            var metadataByStockID: [UUID: (country: String, assetType: String)] = [:]
            for holding in holdingsByPortfolio[index] {
                guard let stock = holding.stock, let stockID = stock.id else { continue }
                metadataByStockID[stockID] = (
                    stock.countryCode ?? "",
                    stock.assetType.rawValue
                )
            }

            for holding in valuation.holdings {
                guard let value = holding.marketValueGBP, value > .zero else {
                    continue
                }
                let metadata = metadataByStockID[holding.stockID]
                if let existing = exposuresByStock[holding.stockID] {
                    exposuresByStock[holding.stockID] = PortfolioRiskHoldingExposure(
                        stockID: holding.stockID,
                        symbol: existing.symbol,
                        companyName: existing.companyName,
                        countryCode: existing.countryCode,
                        assetType: existing.assetType,
                        valueGBP: existing.valueGBP + value
                    )
                } else {
                    exposuresByStock[holding.stockID] = PortfolioRiskHoldingExposure(
                        stockID: holding.stockID,
                        symbol: holding.symbol,
                        companyName: holding.companyName,
                        countryCode: metadata?.country ?? "",
                        assetType: metadata?.assetType ?? "stock",
                        valueGBP: value
                    )
                }
            }
        }

        let concentration = concentrationCalculator.calculate(
            holdings: Array(exposuresByStock.values),
            cashGBP: cashTotal,
            unpricedHoldingCount: unpricedCount,
            stalePriceCount: staleCount
        )

        return PortfolioRiskAnalysisReport(
            metrics: riskCalculator.calculate(
                returns: selectedReturns,
                valuationPoints: selectedValuationPoints
            ),
            concentration: concentration,
            includedPortfolioCount: selectedPortfolios.count,
            selectedPortfolioID: selectedPortfolioID,
            period: period,
            periodStartDate: periodStart,
            returnObservationCount: selectedReturns.count
        )
    }
}
