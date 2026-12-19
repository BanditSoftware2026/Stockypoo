import Foundation
import CoreData

/// Core Data fetches used by the risk analysis. Keeping query construction
/// here lets `PortfolioRiskAnalysisService` read as orchestration.
struct PortfolioRiskDataLoader {

    let context: NSManagedObjectContext

    /// Current holdings for each portfolio, in the same order as `portfolios`.
    func holdings(for portfolios: [Portfolio]) throws -> [[Holding]] {
        var holdingsByPortfolio: [[Holding]] = []
        for portfolio in portfolios {
            let request = NSFetchRequest<Holding>(entityName: "Holding")
            request.predicate = NSPredicate(format: "portfolio == %@", portfolio)
            holdingsByPortfolio.append(try context.fetch(request))
        }
        return holdingsByPortfolio
    }

    /// Every stock that can contribute trading days: stocks currently held,
    /// plus stocks traded during the period (which may since have been sold).
    func involvedStocks(
        portfolios: [Portfolio],
        holdingsByPortfolio: [[Holding]],
        periodStart: Date?,
        asOf date: Date
    ) throws -> [Stock] {
        let currentHoldingStocks = holdingsByPortfolio.flatMap {
            $0.compactMap(\\.stock)
        }

        let tradeRequest = NSFetchRequest<TradeTransaction>(entityName: "TradeTransaction")
        var tradePredicates = [
            NSPredicate(
                format: "portfolio IN %@ AND statusRawValue == %@ AND executedAt < %@",
                portfolios,
                TransactionStatus.completed.rawValue,
                UTCDateBoundary.endExclusive(for: date) as NSDate
            )
        ]
        if let periodStart {
            tradePredicates.append(
                NSPredicate(format: "executedAt >= %@", periodStart as NSDate)
            )
        }
        tradeRequest.predicate = NSCompoundPredicate(
            andPredicateWithSubpredicates: tradePredicates
        )
        let historicalTradeStocks = try context.fetch(tradeRequest).compactMap(\\.stock)

        var stocksByID: [UUID: Stock] = [:]
        for stock in currentHoldingStocks + historicalTradeStocks {
            if let stockID = stock.id { stocksByID[stockID] = stock }
        }
        return Array(stocksByID.values)
    }

    /// Performance snapshots for the portfolios inside the analysis window,
    /// oldest first.
    func snapshots(
        for portfolios: [Portfolio],
        periodStart: Date?,
        asOf date: Date
    ) throws -> [PortfolioPerformanceSnapshot] {
        let request = NSFetchRequest<PortfolioPerformanceSnapshot>(
            entityName: "PortfolioPerformanceSnapshot"
        )
        let snapshotStart = periodStart ?? .distantPast
        request.predicate = NSPredicate(
            format: "portfolio IN %@ AND snapshotDate >= %@ AND snapshotDate < %@",
            portfolios,
            snapshotStart as NSDate,
            UTCDateBoundary.endExclusive(for: date) as NSDate
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "snapshotDate", ascending: true),
            NSSortDescriptor(key: "createdAt", ascending: true)
        ]
        request.relationshipKeyPathsForPrefetching = ["portfolio"]
        return try context.fetch(request)
    }

    /// UTC start-of-day for every date on which any of `stocks` has a stored
    /// price bar inside the window.
    func tradingDates(
        for stocks: [Stock],
        from start: Date,
        asOf date: Date
    ) throws -> Set<Date> {
        guard !stocks.isEmpty else { return [] }

        // Fetch only the trading-date range needed by this analysis.
        let request = NSFetchRequest<DailyPriceBar>(entityName: "DailyPriceBar")
        request.predicate = NSPredicate(
            format: "stock IN %@ AND tradingDate >= %@ AND tradingDate < %@",
            stocks,
            start as NSDate,
            UTCDateBoundary.endExclusive(for: date) as NSDate
        )
        // Materialise fetched rows in bounded batches for large histories.
        request.returnsObjectsAsFaults = false
        request.fetchBatchSize = 500
        let priceBars = try context.fetch(request)
        return Set(
            priceBars.compactMap(\\.tradingDate)
                .map { UTCDateBoundary.startOfDay(for: $0) }
        )
    }
}
