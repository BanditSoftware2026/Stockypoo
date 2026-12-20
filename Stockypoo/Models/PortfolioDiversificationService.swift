import Foundation
import CoreData

struct PortfolioDiversificationService {
    func analyseAsync(
        portfolioObjectIDs: [NSManagedObjectID],
        selectedPortfolioID: UUID?,
        period: PortfolioCorrelationPeriod,
        asOf date: Date = Date(),
        persistentStoreCoordinator: NSPersistentStoreCoordinator
    ) async throws -> PortfolioDiversificationReport {
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = persistentStoreCoordinator
        return try await context.perform {
            let portfolios = portfolioObjectIDs.compactMap {
                try? context.existingObject(with: $0) as? Portfolio
            }.filter { !$0.isArchived }
            return try self.analyse(portfolios: portfolios, selectedPortfolioID: selectedPortfolioID, period: period, asOf: date, in: context)
        }
    }

    func analyse(
        portfolios: [Portfolio],
        selectedPortfolioID: UUID?,
        period: PortfolioCorrelationPeriod,
        asOf date: Date,
        in context: NSManagedObjectContext
    ) throws -> PortfolioDiversificationReport {
        let active = portfolios.filter { portfolio in
            guard !portfolio.isArchived else { return false }
            guard let selectedPortfolioID else { return true }
            return portfolio.id == selectedPortfolioID
        }
        let holdingsRequest = NSFetchRequest<Holding>(entityName: "Holding")
        holdingsRequest.predicate = NSPredicate(format: "portfolio IN %@", active)
        let currentHoldings = try context.fetch(holdingsRequest)
        let stocks = Array(Set(currentHoldings.compactMap(\.stock)))
        let startDate = period.startDate(asOf: date)

        let priceRequest = NSFetchRequest<DailyPriceBar>(entityName: "DailyPriceBar")
        priceRequest.predicate = NSPredicate(
            format: "stock IN %@ AND tradingDate >= %@ AND tradingDate < %@",
            stocks,
            UTCDateBoundary.startOfDay(for: startDate) as NSDate,
            UTCDateBoundary.endExclusive(for: date) as NSDate
        )
        priceRequest.sortDescriptors = [
            NSSortDescriptor(key: "tradingDate", ascending: true),
            NSSortDescriptor(key: "fetchedAt", ascending: true)
        ]
        priceRequest.relationshipKeyPathsForPrefetching = ["stock"]
        priceRequest.returnsObjectsAsFaults = false
        priceRequest.fetchBatchSize = 500
        let bars = try context.fetch(priceRequest)
        var stockIDsMissingAdjustedClose = Set<UUID>()
        for bar in bars where bar.adjustedClosePrice == nil {
            if let id = bar.stock?.id { stockIDsMissingAdjustedClose.insert(id) }
        }
        var pricesByStock: [UUID: [Date: Decimal]] = [:]
        let converter = PortfolioGBPPriceConverter(context: context)
        for bar in bars {
            guard let stock = bar.stock, let stockID = stock.id,
                  let tradingDate = bar.tradingDate else { continue }
            let priceValue = stockIDsMissingAdjustedClose.contains(stockID)
                ? bar.closePrice : (bar.adjustedClosePrice ?? bar.closePrice)
            let rawPrice = priceValue?.decimalValue ?? .zero
            guard rawPrice > .zero else { continue }
            let currency = bar.currencyCode ?? stock.currencyCode ?? "GBP"
            let day = UTCDateBoundary.startOfDay(for: tradingDate)
            guard let gbpPrice = converter.convert(rawPrice, currencyCode: currency, on: day) else { continue }
            pricesByStock[stockID, default: [:]][day] = gbpPrice
        }

        var benchmarkIndexByID: [UUID: MarketIndex] = [:]
        for portfolio in active {
            let links = portfolio.benchmarks?.allObjects as? [PortfolioBenchmark] ?? []
            for link in links {
                guard let index = link.marketIndex, let id = index.id else { continue }
                benchmarkIndexByID[id] = index
            }
        }
        let benchmarkIndices = benchmarkIndexByID.values.sorted {
            ($0.name ?? $0.symbol ?? "") < ($1.name ?? $1.symbol ?? "")
        }
        var benchmarkPrices: [UUID: [Date: Decimal]] = [:]
        var indexDiagnostics: [UUID: PortfolioIndexBarDiagnostics] = [:]
        if !benchmarkIndices.isEmpty {
            let indexRequest = NSFetchRequest<IndexPriceBar>(entityName: "IndexPriceBar")
            indexRequest.predicate = NSPredicate(
                format: "marketIndex IN %@ AND tradingDate >= %@ AND tradingDate < %@",
                benchmarkIndices,
                UTCDateBoundary.startOfDay(for: startDate) as NSDate,
                UTCDateBoundary.endExclusive(for: date) as NSDate
            )
            indexRequest.sortDescriptors = [
                NSSortDescriptor(key: "tradingDate", ascending: true),
                NSSortDescriptor(key: "fetchedAt", ascending: true)
            ]
            indexRequest.relationshipKeyPathsForPrefetching = ["marketIndex"]
            indexRequest.returnsObjectsAsFaults = false
            indexRequest.fetchBatchSize = 500
            for bar in try context.fetch(indexRequest) {
                guard let index = bar.marketIndex, let indexID = index.id else { continue }
                indexDiagnostics[indexID, default: PortfolioIndexBarDiagnostics()].fetched += 1
                guard bar.returnType == index.providerReturnType else {
                    indexDiagnostics[indexID, default: PortfolioIndexBarDiagnostics()].returnTypeMismatch += 1
                    continue
                }
                guard let tradingDate = bar.tradingDate, let storedValue = bar.indexValue else {
                    indexDiagnostics[indexID, default: PortfolioIndexBarDiagnostics()].missingValue += 1
                    continue
                }
                let day = UTCDateBoundary.startOfDay(for: tradingDate)
                guard let gbpValue = converter.convert(storedValue.decimalValue,
                    currencyCode: index.currencyCode ?? "GBP", on: day) else {
                    indexDiagnostics[indexID, default: PortfolioIndexBarDiagnostics()].missingExchangeRate += 1
                    continue
                }
                benchmarkPrices[indexID, default: [:]][day] = gbpValue
                indexDiagnostics[indexID, default: PortfolioIndexBarDiagnostics()].usable += 1
            }
        }

        let valuationService = PortfolioMarketValuationService()
        var valueByStock: [UUID: Decimal] = [:]
        for portfolio in active {
            let valuation = try valuationService.calculate(for: portfolio, asOf: date, in: context)
            for holding in valuation.holdings {
                guard let value = holding.marketValueGBP, value > .zero else { continue }
                valueByStock[holding.stockID, default: .zero] += value
            }
        }

        let stockByID = Dictionary(
            stocks.compactMap { stock in stock.id.map { ($0, stock) } },
            uniquingKeysWith: { first, _ in first }
        )
        let heldStockIDs = Set(currentHoldings.compactMap { $0.stock?.id })
        let pricedIDs = Set(valueByStock.keys)
        let pricedHoldings = pricedIDs.compactMap { stockID -> PortfolioCorrelationHolding? in
            guard let stock = stockByID[stockID], let symbol = stock.symbol else { return nil }
            return PortfolioCorrelationHolding(
                stockID: stockID,
                symbol: symbol,
                companyName: stock.companyName ?? symbol,
                countryCode: stock.countryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? "",
                sector: stock.value(forKey: "sectorCategory") as? String,
                marketValueGBP: valueByStock[stockID] ?? .zero,
                prices: pricesByStock[stockID] ?? [:]
            )
        }.sorted {
            if $0.marketValueGBP != $1.marketValueGBP { return $0.marketValueGBP > $1.marketValueGBP }
            return $0.symbol < $1.symbol
        }

        let totalValue = pricedHoldings.reduce(Decimal.zero) { $0 + $1.marketValueGBP }
        let unpricedCount = max(0, heldStockIDs.count - pricedHoldings.count)
        let coverage = heldStockIDs.isEmpty ? 100.0
            : Double(pricedHoldings.count) / Double(heldStockIDs.count) * 100

        func exposure(_ key: (PortfolioCorrelationHolding) -> String) -> [PortfolioExposureItem] {
            guard totalValue > .zero else { return [] }
            let grouped = Dictionary(grouping: pricedHoldings) { holding in
                let value = key(holding).trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? "Unknown" : value
            }
            return grouped.map { name, holdings in
                let value = holdings.reduce(Decimal.zero) { $0 + $1.marketValueGBP }
                return PortfolioExposureItem(
                    name: name,
                    valueGBP: value,
                    percentage: NSDecimalNumber(decimal: value / totalValue * 100).doubleValue
                )
            }.sorted {
                if $0.valueGBP != $1.valueGBP { return $0.valueGBP > $1.valueGBP }
                return $0.name < $1.name
            }
        }

        let benchmarkComparisons = benchmarkIndices.compactMap { index -> PortfolioBenchmarkCorrelation? in
            guard let indexID = index.id else { return nil }
            let cells = pricedHoldings.map { holding in
                let result = PortfolioCorrelationCalculator.coefficientFromPrices(
                    first: holding.prices,
                    second: benchmarkPrices[indexID] ?? [:]
                )
                return PortfolioCorrelationCell(
                    firstStockID: holding.stockID,
                    secondStockID: indexID,
                    firstSymbol: holding.symbol,
                    secondSymbol: index.name ?? index.symbol ?? "Benchmark",
                    coefficient: result.value,
                    observationCount: result.count
                )
            }
            let diagnostics = indexDiagnostics[indexID] ?? PortfolioIndexBarDiagnostics()
            return PortfolioBenchmarkCorrelation(
                marketIndexID: indexID,
                name: index.name ?? index.symbol ?? "Benchmark",
                cells: cells,
                availablePriceCount: diagnostics.usable,
                unavailableReason: diagnostics.unavailableReason
            )
        }

        return PortfolioDiversificationReport(
            holdings: pricedHoldings,
            correlations: PortfolioCorrelationCalculator.matrix(
                holdings: Array(pricedHoldings.prefix(12))
            ),
            benchmarkCorrelations: benchmarkComparisons,
            countryExposure: exposure(\.countryCode),
            sectorExposure: exposure { $0.sector ?? "Unknown" },
            totalMarketValueGBP: totalValue,
            pricedHoldingCount: pricedHoldings.count,
            unpricedHoldingCount: unpricedCount,
            priceCoveragePercentage: coverage,
            period: period,
            minimumObservations: PortfolioCorrelationCalculator.minimumObservations,
            requestedStartDate: startDate
        )
    }
}
