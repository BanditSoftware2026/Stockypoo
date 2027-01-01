import Foundation
import CoreData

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
        // Crypto trades every day. Alongside other assets its weekend prices
        // are left out, so those moves fall into the next weekday return. A
        // crypto-only analysis keeps every day and annualises over a full year.
        let cryptoCount = involvedStocks.filter { $0.assetType == .crypto }.count
        let isCryptoOnly = cryptoCount > 0 && cryptoCount == involvedStocks.count
        let isMixedWithCrypto = cryptoCount > 0 && !isCryptoOnly

        let priceDates = try loader.tradingDates(
            for: involvedStocks,
            from: priceHistoryStart(
                periodStart: periodStart,
                snapshots: snapshots,
                portfolios: selectedPortfolios,
                asOf: date
            ),
            asOf: date
        )
        let tradingDates = isMixedWithCrypto ? weekdays(in: priceDates) : priceDates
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
            let aggregator = PortfolioRiskSeriesAggregator(
                inceptionDays: selectedPortfolios.map {
                    PortfolioRiskInceptionDay.inceptionDay(for: $0)
                }
            )
            selectedReturns = aggregator.combinedReturns(from: returnsByPortfolio)
            selectedValuationPoints = aggregator.combinedValuations(
                from: valuationPointsByPortfolio
            )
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
                valuationPoints: selectedValuationPoints,
                periodsPerYear: isCryptoOnly ? 365 : 252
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
                        beta: metadata?.beta,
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
    ) -> [UUID: (country: String, assetType: String, beta: Double?)] {
        var metadataByStockID: [UUID: (country: String, assetType: String, beta: Double?)] = [:]
        for holding in holdings {
            guard let stock = holding.stock, let stockID = stock.id else { continue }
            metadataByStockID[stockID] = (
                stock.countryCode ?? "",
                stock.assetType.rawValue,
                stock.providerBeta?.doubleValue
            )
        }
        return metadataByStockID
    }

    private func weekdays(in dates: Set<Date>) -> Set<Date> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return dates.filter { !calendar.isDateInWeekend($0) }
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
