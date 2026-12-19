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

    static func latestPerUTCDay(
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
}

enum PortfolioRiskInceptionDay {
    static func inceptionDay(
        for portfolio: Portfolio,
        localCalendar: Calendar = .current
    ) -> Date {
        if let startDate = portfolio.startDate {
            let components = localCalendar.dateComponents(
                [.year, .month, .day],
                from: startDate
            )
            var utcCalendar = Calendar(identifier: .gregorian)
            utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
            return utcCalendar.date(from: components)!
        }
        if let createdAt = portfolio.createdAt {
            return UTCDateBoundary.startOfDay(for: createdAt)
        }
        return .distantPast
    }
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

        // Share duplicate-day selection with the service's valuation series.
        let ordered = PortfolioRiskValuePoint.latestPerUTCDay(from: points)
            .filter { tradingDays.contains(calendar.startOfDay(for: $0.date)) }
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

        let drawdown: DrawdownSummary
        if let valuationPoints, !valuationPoints.isEmpty {
            drawdown = drawdownFromValuations(
                valuationPoints,
                defaultMaximumDate: observations[0].date
            )
        } else {
            drawdown = drawdownFromReturns(observations)
        }

        return PortfolioRiskMetrics(
            annualisedVolatilityPercent: annualisedVolatilityPercent(
                of: observations.map(\.dailyReturn)
            ),
            maximumDrawdownPercent: drawdown.maximumPercent,
            currentDrawdownPercent: drawdown.currentPercent,
            maximumDrawdownDate: drawdown.maximumDate,
            observationCount: observations.count,
            drawdownSeries: drawdown.series
        )
    }

    // MARK: - Volatility

    /// Sample standard deviation of daily returns, annualised with 252
    /// sessions. Requires at least two returns.
    private func annualisedVolatilityPercent(of dailyReturns: [Double]) -> Double {
        let mean = dailyReturns.reduce(0, +) / Double(dailyReturns.count)
        let squaredDeviationTotal = dailyReturns.reduce(0.0) {
            $0 + pow($1 - mean, 2)
        }
        let sampleVariance = squaredDeviationTotal / Double(dailyReturns.count - 1)
        return sqrt(sampleVariance) * sqrt(252) * 100
    }

    // MARK: - Drawdown

    /// Running drawdown state shared by both drawdown methods.
    private struct DrawdownSummary {
        var maximumPercent = 0.0
        var maximumDate: Date
        var currentPercent = 0.0
        var series: [PortfolioRiskDrawdownPoint] = []

        mutating func record(drawdown: Double, on date: Date) {
            currentPercent = drawdown
            if drawdown < maximumPercent {
                maximumPercent = drawdown
                maximumDate = date
            }
            series.append(PortfolioRiskDrawdownPoint(date: date, percentage: drawdown))
        }
    }

    /// Drawdown from successive actual valuations, not the filtered
    /// adjacent-day return series. A gap therefore cannot hide a loss.
    private func drawdownFromValuations(
        _ valuationPoints: [PortfolioRiskValuePoint],
        defaultMaximumDate: Date
    ) -> DrawdownSummary {
        var summary = DrawdownSummary(maximumDate: defaultMaximumDate)
        let orderedPoints = valuationPoints.sorted { $0.date < $1.date }
        var peakValue = orderedPoints[0].valueGBP
        summary.series.reserveCapacity(orderedPoints.count)
        for point in orderedPoints where point.valueGBP >= .zero {
            peakValue = max(peakValue, point.valueGBP)
            let drawdown = peakValue > .zero
                ? (NSDecimalNumber(decimal: point.valueGBP / peakValue).doubleValue - 1) * 100
                : 0
            summary.record(drawdown: drawdown, on: point.date)
        }
        return summary
    }

    /// Drawdown of an index compounded from daily returns, starting at 100.
    /// Used when no valuation series is supplied. Requires at least one return.
    private func drawdownFromReturns(
        _ observations: [PortfolioRiskReturnObservation]
    ) -> DrawdownSummary {
        var summary = DrawdownSummary(maximumDate: observations[0].date)
        var indexValue = 100.0
        var peakValue = 100.0
        summary.series.reserveCapacity(observations.count)
        for observation in observations {
            indexValue *= (1 + observation.dailyReturn)
            peakValue = max(peakValue, indexValue)
            summary.record(
                drawdown: (indexValue / peakValue - 1) * 100,
                on: observation.date
            )
        }
        return summary
    }
}

struct PortfolioRiskHoldingExposure: Identifiable {
    let stockID: UUID
    let symbol: String
    let companyName: String
    let countryCode: String
    let assetType: String
    var valueGBP: Decimal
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
                    let portfolios = portfolioObjectIDs.compactMap { objectID -> Portfolio? in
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
            UTCDateBoundary.startOfDay(for: $0)
        }

        let loader = PortfolioRiskDataLoader(context: context)

        let holdingsByPortfolio = try loader.holdings(for: selectedPortfolios)
        let involvedStocks = try loader.involvedStocks(
            portfolios: selectedPortfolios,
            holdingsByPortfolio: holdingsByPortfolio,
            periodStart: periodStart,
            asOf: date
        )
        let snapshots = try loader.snapshots(
            for: selectedPortfolios,
            periodStart: periodStart,
            asOf: date
        )
        let tradingDates = try loader.tradingDates(
            for: involvedStocks,
            from: priceHistoryStart(
                periodStart: periodStart,
                snapshots: snapshots,
                portfolios: selectedPortfolios,
                asOf: date
            ),
            asOf: date
        )
        let valuationPointsByPortfolio = periodValuationPoints(
            snapshots: snapshots,
            portfolios: selectedPortfolios,
            tradingDates: tradingDates,
            periodStart: periodStart,
            asOf: date
        )
        // Returns for a selected period must use a baseline that is also
        // inside the period, so a valuation before the selected start date
        // cannot create an artificial first period return.
        let returnsByPortfolio = valuationPointsByPortfolio.map { points in
            riskCalculator.dailyReturns(from: points, tradingDates: tradingDates)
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
                    return PortfolioRiskInceptionDay.inceptionDay(for: portfolio)
                        < UTCDateBoundary.startOfDay(for: date)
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
                    return PortfolioRiskInceptionDay.inceptionDay(for: portfolio) < day
                }.count
                guard expectedPortfolioCount > 0,
                      values.count == expectedPortfolioCount else { return nil }
                let total = values.values.reduce(Decimal.zero, +)
                return PortfolioRiskValuePoint(date: day, valueGBP: total)
            }.sorted { $0.date < $1.date }
        }

        let concentration = try buildConcentration(
            portfolios: selectedPortfolios,
            holdingsByPortfolio: holdingsByPortfolio,
            asOf: date,
            in: context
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

    /// Current-value concentration across the portfolios: priced, positive
    /// holdings merged by stock, plus cash and valuation-quality counts.
    private func buildConcentration(
        portfolios: [Portfolio],
        holdingsByPortfolio: [[Holding]],
        asOf date: Date,
        in context: NSManagedObjectContext
    ) throws -> PortfolioRiskConcentration {
        var exposuresByStock: [UUID: PortfolioRiskHoldingExposure] = [:]
        var cashTotal: Decimal = .zero
        var unpricedCount = 0
        var staleCount = 0

        for (index, portfolio) in portfolios.enumerated() {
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

            let metadataByStockID = stockMetadata(for: holdingsByPortfolio[index])

            for holding in valuation.holdings {
                guard let value = holding.marketValueGBP, value > .zero else {
                    continue
                }
                if var existing = exposuresByStock[holding.stockID] {
                    // Same stock held in another portfolio: add to the total and
                    // keep the descriptive fields from the first portfolio seen.
                    existing.valueGBP += value
                    exposuresByStock[holding.stockID] = existing
                } else {
                    let metadata = metadataByStockID[holding.stockID]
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

        return concentrationCalculator.calculate(
            holdings: Array(exposuresByStock.values),
            cashGBP: cashTotal,
            unpricedHoldingCount: unpricedCount,
            stalePriceCount: staleCount
        )
    }

    /// Country and asset type for each stock in a portfolio's holdings.
    private func stockMetadata(
        for holdings: [Holding]
    ) -> [UUID: (country: String, assetType: String)] {
        var metadataByStockID: [UUID: (country: String, assetType: String)] = [:]
        for holding in holdings {
            guard let stock = holding.stock, let stockID = stock.id else { continue }
            metadataByStockID[stockID] = (
                stock.countryCode ?? "",
                stock.assetType.rawValue
            )
        }
        return metadataByStockID
    }
    }

    /// Earliest date from which price bars are needed to build the trading
    /// calendar for this analysis.
    private func priceHistoryStart(
        periodStart: Date?,
        snapshots: [PortfolioPerformanceSnapshot],
        portfolios: [Portfolio],
        asOf date: Date
    ) -> Date {
        let earliestSnapshotDate = snapshots
            .compactMap(\.snapshotDate)
            .min()
        return periodStart
            ?? earliestSnapshotDate.map { UTCDateBoundary.startOfDay(for: $0) }
            ?? portfolios.map {
                PortfolioRiskInceptionDay.inceptionDay(for: $0)
            }.min()
            ?? date
    }

    /// One valuation series per portfolio (same order as `portfolios`):
    /// complete snapshots only, not after `date`, latest per UTC day, on
    /// trading dates, and inside the selected period.
    private func periodValuationPoints(
        snapshots: [PortfolioPerformanceSnapshot],
        portfolios: [Portfolio],
        tradingDates: Set<Date>,
        periodStart: Date?,
        asOf date: Date
    ) -> [[PortfolioRiskValuePoint]] {
        // Group once, rather than scanning every snapshot for every portfolio.
        // Snapshots arrive oldest first and keep that order within each group.
        var pointsByPortfolioID: [NSManagedObjectID: [PortfolioRiskValuePoint]] = [:]
        for snapshot in snapshots {
            guard let portfolioID = snapshot.portfolio?.objectID,
                  snapshot.isValuationComplete,
                  let snapshotDate = snapshot.snapshotDate,
                  snapshotDate <= date,
                  let value = snapshot.totalPortfolioValueGBP?.decimalValue,
                  value > .zero else {
                continue
            }
            pointsByPortfolioID[portfolioID, default: []].append(
                PortfolioRiskValuePoint(date: snapshotDate, valueGBP: value)
            )
        }

        return portfolios.map { portfolio in
            let points = pointsByPortfolioID[portfolio.objectID] ?? []
            return PortfolioRiskValuePoint.latestPerUTCDay(from: points)
                .filter { point in
                    let day = UTCDateBoundary.startOfDay(for: point.date)
                    guard tradingDates.contains(day) else { return false }
                    guard let periodStart else { return true }
                    return day >= periodStart
                }
        }
    }
}
