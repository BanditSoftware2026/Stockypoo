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
    /// A missing trading-day valuation is skipped; gaps longer than seven
    /// calendar days are excluded rather than treated as one daily return.
    func dailyReturns(
        from points: [PortfolioRiskValuePoint],
        tradingDates: Set<Date>? = nil
    ) -> [PortfolioRiskReturnObservation] {
        let sorted = points.sorted { $0.date < $1.date }
        guard sorted.count > 1 else { return [] }

        let ordered = sorted.reduce(into: [PortfolioRiskValuePoint]()) { result, point in
            if let last = result.last, last.date == point.date {
                result[result.count - 1] = point
            } else {
                result.append(point)
            }
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        var observations: [PortfolioRiskReturnObservation] = []
        var previous = ordered[0]

        for current in ordered.dropFirst() {
            let currentDay = calendar.startOfDay(for: current.date)
            if let tradingDates, !tradingDates.contains(currentDay) {
                continue
            }

            let dayGap = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: previous.date),
                to: currentDay
            ).day ?? 0

            guard dayGap > 0,
                  dayGap <= 7,
                  previous.valueGBP > .zero,
                  current.valueGBP >= .zero else {
                previous = current
                continue
            }

            let ratio = NSDecimalNumber(
                decimal: current.valueGBP / previous.valueGBP
            ).doubleValue
            let dailyReturn = ratio - 1
            if dailyReturn.isFinite && dailyReturn > -1 {
                observations.append(
                    PortfolioRiskReturnObservation(
                        date: current.date,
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
        returns: [PortfolioRiskReturnObservation]
    ) -> PortfolioRiskMetrics? {
        let observations = returns.sorted { $0.date < $1.date }
            .filter { $0.dailyReturn.isFinite && $0.dailyReturn > -1 }
        guard observations.count >= 2 else { return nil }

        let values = observations.map(\.dailyReturn)
        let mean = values.reduce(0, +) / Double(values.count)
        let squaredDeviationTotal = values.reduce(0.0) {
            $0 + pow($1 - mean, 2)
        }
        let sampleVariance = squaredDeviationTotal / Double(values.count - 1)
        let annualisedVolatility = sqrt(sampleVariance) * sqrt(252) * 100

        var indexValue = 100.0
        var peakValue = 100.0
        var maximumDrawdown = 0.0
        var maximumDrawdownDate = observations[0].date
        var currentDrawdown = 0.0
        var drawdownSeries = [
            PortfolioRiskDrawdownPoint(
                date: observations[0].date,
                percentage: 0
            )
        ]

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
                PortfolioRiskDrawdownPoint(
                    date: observation.date,
                    percentage: drawdown
                )
            )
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
    let periodStartDate: Date?
}

struct PortfolioRiskAnalysisService {

    private let riskCalculator = PortfolioRiskCalculator()
    private let concentrationCalculator = PortfolioRiskConcentrationCalculator()
    private let valuationService = PortfolioMarketValuationService()

    func analyse(
        portfolios: [Portfolio],
        snapshots: [PortfolioPerformanceSnapshot],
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
        let periodStart = period.startDate(asOf: date)

        var holdingsByPortfolio: [[Holding]] = []
        for portfolio in selectedPortfolios {
            let request = NSFetchRequest<Holding>(entityName: "Holding")
            request.predicate = NSPredicate(format: "portfolio == %@", portfolio)
            holdingsByPortfolio.append(try context.fetch(request))
        }
        let heldStocks = holdingsByPortfolio.flatMap { $0.compactMap(\.stock) }
        let selectedPortfolioIDs = Set(selectedPortfolios.map(\.objectID))
        let earliestSnapshotDate = snapshots
            .filter { snapshot in
                guard let portfolioID = snapshot.portfolio?.objectID else { return false }
                return selectedPortfolioIDs.contains(portfolioID)
            }
            .compactMap { $0.snapshotDate ?? $0.createdAt }
            .min()
        let earliestRelevantDate = periodStart
            ?? earliestSnapshotDate
            ?? selectedPortfolios.compactMap { $0.startDate ?? $0.createdAt }.min()
            ?? date
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let priceHistoryStart = utcCalendar.date(
            byAdding: .day,
            value: -7,
            to: earliestRelevantDate
        ) ?? earliestRelevantDate

        var tradingDates = Set<Date>()
        if !heldStocks.isEmpty {
            let priceRequest = NSFetchRequest<DailyPriceBar>(entityName: "DailyPriceBar")
            priceRequest.predicate = NSPredicate(
                format: "stock IN %@ AND tradingDate >= %@ AND tradingDate < %@",
                heldStocks,
                priceHistoryStart as NSDate,
                UTCDateBoundary.endExclusive(for: date) as NSDate
            )
            priceRequest.propertiesToFetch = ["tradingDate"]
            priceRequest.returnsObjectsAsFaults = false
            tradingDates = Set(
                try context.fetch(priceRequest).compactMap { bar in
                    bar.tradingDate.map { UTCDateBoundary.startOfDay(for: $0) }
                }
            )
        }

        var returnsByPortfolio: [[PortfolioRiskReturnObservation]] = []
        for portfolio in selectedPortfolios {
            let points = snapshots.compactMap { snapshot -> PortfolioRiskValuePoint? in
                guard snapshot.portfolio?.objectID == portfolio.objectID,
                      snapshot.isValuationComplete,
                      let snapshotDate = snapshot.snapshotDate ?? snapshot.createdAt,
                      snapshotDate <= date,
                      let value = snapshot.totalPortfolioValueGBP?.decimalValue,
                      value > .zero else {
                    return nil
                }
                return PortfolioRiskValuePoint(date: snapshotDate, valueGBP: value)
            }
            let returns = riskCalculator.dailyReturns(
                from: points,
                tradingDates: tradingDates
            ).filter {
                guard let periodStart else { return true }
                return $0.date >= periodStart
            }
            returnsByPortfolio.append(returns)
        }

        let selectedReturns: [PortfolioRiskReturnObservation]
        if selectedPortfolioID != nil {
            selectedReturns = returnsByPortfolio.first ?? []
        } else {
            struct WeightedReturn {
                var weightedReturnTotal = 0.0
                var startingCapitalTotal = 0.0
            }
            var returnsByDate: [Date: WeightedReturn] = [:]
            var returnCountsByDate: [Date: Int] = [:]
            for portfolioReturns in returnsByPortfolio {
                for observation in portfolioReturns {
                    var aggregate = returnsByDate[observation.date] ?? WeightedReturn()
                    aggregate.weightedReturnTotal +=
                        observation.dailyReturn * observation.startingValueGBP
                    aggregate.startingCapitalTotal += observation.startingValueGBP
                    returnsByDate[observation.date] = aggregate
                    returnCountsByDate[observation.date, default: 0] += 1
                }
            }
            selectedReturns = returnsByDate.compactMap { date, aggregate in
                let expectedPortfolioCount = selectedPortfolios.filter { portfolio in
                    let inceptionDate: Date
                    if let startDate = portfolio.startDate {
                        inceptionDate = UTCDateBoundary.localCalendarDayAsUTC(for: startDate)
                    } else if let createdAt = portfolio.createdAt {
                        inceptionDate = UTCDateBoundary.localCalendarDayAsUTC(for: createdAt)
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
            metrics: riskCalculator.calculate(returns: selectedReturns),
            concentration: concentration,
            includedPortfolioCount: selectedPortfolios.count,
            periodStartDate: periodStart
        )
    }
}
