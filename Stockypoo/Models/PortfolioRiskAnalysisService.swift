import Foundation
import CoreData

struct PortfolioRiskAnalysisService {

    private let riskCalculator = PortfolioRiskCalculator()
    private let concentrationCalculator = PortfolioRiskConcentrationCalculator()
    private let betaCalculator = PortfolioBetaCalculator()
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

        // Beta covers every active portfolio, so load and value them all once.
        let activeHoldings = try loader.holdings(for: activePortfolios)
        let holdingsByPortfolio = zip(activePortfolios, activeHoldings)
            .filter { selectedPortfolios.contains($0.0) }
            .map { $0.1 }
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

        let exposures = try portfolioExposures(
            portfolios: activePortfolios,
            holdingsByPortfolio: activeHoldings,
            asOf: date,
            in: context
        )
        let selectedExposures = exposures.filter { exposure in
            guard let selectedPortfolioID else { return true }
            return exposure.portfolioID == selectedPortfolioID
        }

        return PortfolioRiskAnalysisReport(
            metrics: riskCalculator.calculate(
                returns: selectedReturns,
                valuationPoints: selectedValuationPoints
            ),
            concentration: buildConcentration(from: selectedExposures),
            beta: buildBetaReport(from: exposures),
            includedPortfolioCount: selectedPortfolios.count,
            selectedPortfolioID: selectedPortfolioID,
            period: period,
            periodStartDate: periodStart,
            returnObservationCount: selectedReturns.count
        )
    }

    /// Values each portfolio once: its priced, positive holdings, cash and
    /// valuation-quality counts.
    private func portfolioExposures(
        portfolios: [Portfolio],
        holdingsByPortfolio: [[Holding]],
        asOf date: Date,
        in context: NSManagedObjectContext
    ) throws -> [PortfolioRiskPortfolioExposure] {
        try zip(portfolios, holdingsByPortfolio).map { portfolio, holdings in
            let valuation = try valuationService.calculate(
                for: portfolio,
                asOf: date,
                in: context
            )
            let metadataByStockID = stockMetadata(for: holdings)
            let exposures = valuation.holdings.compactMap {
                holding -> PortfolioRiskHoldingExposure? in
                guard let value = holding.marketValueGBP, value > .zero else {
                    return nil
                }
                let metadata = metadataByStockID[holding.stockID]
                return PortfolioRiskHoldingExposure(
                    stockID: holding.stockID,
                    symbol: holding.symbol,
                    companyName: holding.companyName,
                    countryCode: metadata?.country ?? "",
                    assetType: metadata?.assetType ?? "stock",
                    beta: metadata?.beta,
                    valueGBP: value
                )
            }

            return PortfolioRiskPortfolioExposure(
                portfolioID: valuation.portfolioID,
                name: portfolio.name ?? "Unnamed portfolio",
                holdings: exposures,
                cashGBP: (portfolio.cashBalanceGBP ?? .zero).decimalValue,
                unpricedHoldingCount: valuation.missingPriceCount
                    + valuation.missingExchangeRateCount
                    + valuation.skippedHoldingCount,
                stalePriceCount: valuation.staleHoldingCount
            )
        }
    }

    /// Current-value concentration, with the same stock merged across portfolios.
    private func buildConcentration(
        from exposures: [PortfolioRiskPortfolioExposure]
    ) -> PortfolioRiskConcentration {
        var holdingsByStock: [UUID: PortfolioRiskHoldingExposure] = [:]
        for holding in exposures.flatMap(\.holdings) {
            // Keep the descriptive fields from the first portfolio seen.
            if var existing = holdingsByStock[holding.stockID] {
                existing.valueGBP += holding.valueGBP
                holdingsByStock[holding.stockID] = existing
            } else {
                holdingsByStock[holding.stockID] = holding
            }
        }

        return concentrationCalculator.calculate(
            holdings: Array(holdingsByStock.values),
            cashGBP: exposures.reduce(.zero) { $0 + $1.cashGBP },
            unpricedHoldingCount: exposures.reduce(0) { $0 + $1.unpricedHoldingCount },
            stalePriceCount: exposures.reduce(0) { $0 + $1.stalePriceCount }
        )
    }

    /// Beta per portfolio, plus all holdings and cash weighted together.
    private func buildBetaReport(
        from exposures: [PortfolioRiskPortfolioExposure]
    ) -> PortfolioBetaReport {
        PortfolioBetaReport(
            combined: betaCalculator.calculate(
                holdings: exposures.flatMap(\.holdings),
                cashGBP: exposures.reduce(.zero) { $0 + $1.cashGBP },
                unpricedHoldingCount: exposures.reduce(0) { $0 + $1.unpricedHoldingCount }
            ),
            portfolios: exposures.map { exposure in
                PortfolioBetaRow(
                    id: exposure.portfolioID,
                    name: exposure.name,
                    result: betaCalculator.calculate(
                        holdings: exposure.holdings,
                        cashGBP: exposure.cashGBP,
                        unpricedHoldingCount: exposure.unpricedHoldingCount
                    )
                )
            }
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
