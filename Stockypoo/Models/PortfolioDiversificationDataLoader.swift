import Foundation
import CoreData

/// Fetches and converts the data behind the diversification report. All Core
/// Data access for the report lives here; the calculation is done elsewhere.
struct PortfolioDiversificationDataLoader {
    private struct IndexPriceData {
        var prices: [UUID: [Date: Decimal]] = [:]
        var diagnostics: [UUID: PortfolioIndexBarDiagnostics] = [:]
    }

    func load(
        portfolios: [Portfolio],
        selectedPortfolioID: UUID?,
        period: PortfolioCorrelationPeriod,
        asOf date: Date,
        in context: NSManagedObjectContext
    ) throws -> PortfolioDiversificationInput {
        let active = portfolios.filter { portfolio in
            guard !portfolio.isArchived else { return false }
            guard let selectedPortfolioID else { return true }
            return portfolio.id == selectedPortfolioID
        }
        let holdingsRequest: NSFetchRequest<Holding> = Holding.fetchRequest()
        holdingsRequest.predicate = NSPredicate(format: "portfolio IN %@", active)
        let currentHoldings = try context.fetch(holdingsRequest)
        let stocks = Array(Set(currentHoldings.compactMap(\.stock)))
        let startDate = period.startDate(asOf: date)

        // One converter for stocks and indices so each FX rate is looked up once.
        let converter = PortfolioGBPPriceConverter(context: context)
        let pricesByStock = try stockPrices(
            for: stocks, from: startDate, through: date, converter: converter, in: context
        )
        let benchmarkIndices = Self.benchmarkIndices(for: active)
        let indexData = try indexPrices(
            for: benchmarkIndices, from: startDate, through: date, converter: converter, in: context
        )
        let valueByStock = try marketValueByStock(for: active, asOf: date, in: context)

        let stockByID = Dictionary(
            stocks.compactMap { stock in stock.id.map { ($0, stock) } },
            uniquingKeysWith: { first, _ in first }
        )
        return PortfolioDiversificationInput(
            period: period,
            requestedStartDate: startDate,
            heldStockIDs: Set(currentHoldings.compactMap { $0.stock?.id }),
            stocksByID: stockByID.mapValues { stock in
                PortfolioDiversificationStockInfo(
                    symbol: stock.symbol,
                    companyName: stock.companyName,
                    countryCode: stock.countryCode,
                    sector: stock.classification.sector
                )
            },
            valueByStock: valueByStock,
            pricesByStock: pricesByStock,
            benchmarks: benchmarkIndices.compactMap { index in
                index.id.map {
                    PortfolioDiversificationBenchmarkInfo(
                        indexID: $0,
                        name: index.name ?? index.symbol ?? "Benchmark"
                    )
                }
            },
            benchmarkPrices: indexData.prices,
            indexDiagnostics: indexData.diagnostics
        )
    }

    /// Daily GBP prices per stock. A stock whose bars only partly have adjusted
    /// closes falls back to raw closes throughout, so adjusted and raw prices
    /// are never mixed in one series.
    private func stockPrices(
        for stocks: [Stock],
        from startDate: Date,
        through date: Date,
        converter: PortfolioGBPPriceConverter,
        in context: NSManagedObjectContext
    ) throws -> [UUID: [Date: Decimal]] {
        let priceRequest: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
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
        for bar in bars {
            guard let stock = bar.stock, let stockID = stock.id,
                  let tradingDate = bar.tradingDate else { continue }
            let priceValue = stockIDsMissingAdjustedClose.contains(stockID)
                ? bar.closePrice : (bar.adjustedClosePrice ?? bar.closePrice)
            let rawPrice = priceValue?.decimalValue ?? .zero
            guard rawPrice > .zero else { continue }
            let currency = bar.currencyCode ?? stock.currencyCode ?? CurrencyCode.gbp
            let day = UTCDateBoundary.startOfDay(for: tradingDate)
            guard let gbpPrice = converter.convert(rawPrice, currencyCode: currency, on: day) else { continue }
            pricesByStock[stockID, default: [:]][day] = gbpPrice
        }
        return pricesByStock
    }

    /// The distinct benchmark indices linked to the portfolios, sorted by name
    /// so sections keep a stable order.
    private static func benchmarkIndices(for portfolios: [Portfolio]) -> [MarketIndex] {
        var benchmarkIndexByID: [UUID: MarketIndex] = [:]
        for portfolio in portfolios {
            let links = portfolio.benchmarks?.allObjects as? [PortfolioBenchmark] ?? []
            for link in links {
                guard let index = link.marketIndex, let id = index.id else { continue }
                benchmarkIndexByID[id] = index
            }
        }
        return benchmarkIndexByID.values.sorted {
            ($0.name ?? $0.symbol ?? "") < ($1.name ?? $1.symbol ?? "")
        }
    }

    /// Daily GBP index values per index, plus counts of bars dropped at each
    /// stage so an empty series can be explained to the user.
    private func indexPrices(
        for benchmarkIndices: [MarketIndex],
        from startDate: Date,
        through date: Date,
        converter: PortfolioGBPPriceConverter,
        in context: NSManagedObjectContext
    ) throws -> IndexPriceData {
        var data = IndexPriceData()
        guard !benchmarkIndices.isEmpty else { return data }

        let indexRequest: NSFetchRequest<IndexPriceBar> = IndexPriceBar.fetchRequest()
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
            data.diagnostics[indexID, default: PortfolioIndexBarDiagnostics()].fetched += 1
            guard bar.returnType == index.providerReturnType else {
                data.diagnostics[indexID, default: PortfolioIndexBarDiagnostics()].returnTypeMismatch += 1
                continue
            }
            guard let tradingDate = bar.tradingDate, let storedValue = bar.indexValue else {
                data.diagnostics[indexID, default: PortfolioIndexBarDiagnostics()].missingValue += 1
                continue
            }
            let day = UTCDateBoundary.startOfDay(for: tradingDate)
            guard let gbpValue = converter.convert(storedValue.decimalValue,
                currencyCode: index.currencyCode ?? CurrencyCode.gbp, on: day) else {
                data.diagnostics[indexID, default: PortfolioIndexBarDiagnostics()].missingExchangeRate += 1
                continue
            }
            data.prices[indexID, default: [:]][day] = gbpValue
            data.diagnostics[indexID, default: PortfolioIndexBarDiagnostics()].usable += 1
        }
        return data
    }

    /// Current GBP market value per stock across the portfolios.
    private func marketValueByStock(
        for portfolios: [Portfolio],
        asOf date: Date,
        in context: NSManagedObjectContext
    ) throws -> [UUID: Decimal] {
        let valuationService = PortfolioMarketValuationService()
        var valueByStock: [UUID: Decimal] = [:]
        for portfolio in portfolios {
            let valuation = try valuationService.calculate(for: portfolio, asOf: date, in: context)
            for holding in valuation.holdings {
                guard let value = holding.marketValueGBP, value > .zero else { continue }
                valueByStock[holding.stockID, default: .zero] += value
            }
        }
        return valueByStock
    }
}
