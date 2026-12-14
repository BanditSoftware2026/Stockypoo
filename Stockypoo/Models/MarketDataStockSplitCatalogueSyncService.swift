import Foundation
import CoreData

struct MarketDataStockSplitCatalogueSyncItemResult {
    let stockID: UUID
    let symbol: String
    let companyName: String
    let syncSummary: MarketDataStockSplitSyncSummary?
    let failureMessage: String?
    let isDeferred: Bool

    var succeeded: Bool { syncSummary != nil }
}

struct MarketDataStockSplitCatalogueSyncSummary {
    let results: [MarketDataStockSplitCatalogueSyncItemResult]
    let pendingCount: Int

    var totalCount: Int { results.filter { !$0.isDeferred }.count + pendingCount }
    var succeededCount: Int { results.filter { $0.succeeded }.count }
    var failedCount: Int { results.filter { !$0.succeeded && !$0.isDeferred }.count }
    var importedCount: Int {
        results.reduce(0) {
            $0 + ($1.syncSummary?.imported.totalCount ?? 0)
        }
    }
    var deletedCount: Int {
        results.reduce(0) { $0 + ($1.syncSummary?.imported.deletedCount ?? 0) }
    }
}

/// Synchronises split history for each active catalogue investment.
struct MarketDataStockSplitCatalogueSyncService {
    private let stockSyncService: MarketDataStockSplitSyncService

    init(stockSyncService: MarketDataStockSplitSyncService = MarketDataStockSplitSyncService()) {
        self.stockSyncService = stockSyncService
    }

    func synchroniseActiveStocks(
        from startDate: Date,
        through endDate: Date,
        using provider: MarketDataStockSplitProvider,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date(),
        progress: ((Int, Int, String) -> Void)? = nil
    ) async throws -> MarketDataStockSplitCatalogueSyncSummary {
        guard startDate <= endDate else {
            throw MarketDataSyncError.invalidDateRange
        }

        let stocks = try await context.perform {
            let request: NSFetchRequest<Stock> = Stock.fetchRequest()
            request.predicate = NSPredicate(format: "%K == YES", #keyPath(Stock.isActive))
            let catalogueStocks = try context.fetch(request)
            try context.obtainPermanentIDs(for: catalogueStocks)
            let snapshots = try catalogueStocks.compactMap { stock -> SplitStockSnapshot? in
                guard let id = stock.id else { return nil }
                let syncState = try context.marketDataSyncState(
                    for: stock,
                    providerIdentifier: provider.identifier + ":splits"
                )
                return SplitStockSnapshot(
                    objectID: stock.objectID,
                    id: id,
                    symbol: stock.symbol ?? "",
                    companyName: stock.companyName ?? stock.symbol ?? "Unknown stock",
                    lastSyncedAt: syncState?.lastSyncedAt
                )
            }
            return snapshots.sorted {
                switch ($0.lastSyncedAt, $1.lastSyncedAt) {
                case (nil, nil): return $0.symbol < $1.symbol
                case (nil, _): return true
                case (_, nil): return false
                case let (left?, right?):
                    return left == right ? $0.symbol < $1.symbol : left < right
                }
            }
        }

        var results: [MarketDataStockSplitCatalogueSyncItemResult] = []
        for snapshot in stocks {
            try Task.checkCancellation()

            let stockContext = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            stockContext.parent = context
            stockContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

            do {
                let stock = try await stockContext.perform {
                    try stockContext.existingObject(with: snapshot.objectID) as? Stock
                }

                guard let stock else {
                    throw MarketDataSyncError.missingStockIdentity
                }

                let summary = try await stockSyncService.synchronise(
                    stock: stock,
                    from: startDate,
                    through: endDate,
                    using: provider,
                    in: stockContext,
                    fetchedAt: fetchedAt
                )

                try await stockContext.perform {
                    if stockContext.hasChanges {
                        try stockContext.save()
                    }
                }

                results.append(
                    MarketDataStockSplitCatalogueSyncItemResult(
                        stockID: snapshot.id,
                        symbol: snapshot.symbol,
                        companyName: snapshot.companyName,
                        syncSummary: summary,
                        failureMessage: nil,
                        isDeferred: false
                    )
                )
            } catch {
                await stockContext.perform {
                    stockContext.rollback()
                }

                if error is CancellationError {
                    throw CancellationError()
                }

                let nsError = error as NSError
                if Task.isCancelled
                    || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) {
                    throw CancellationError()
                }

                let shouldPause = Self.shouldPauseQueue(for: error)
                results.append(
                    MarketDataStockSplitCatalogueSyncItemResult(
                        stockID: snapshot.id,
                        symbol: snapshot.symbol,
                        companyName: snapshot.companyName,
                        syncSummary: nil,
                        failureMessage: error.localizedDescription,
                        isDeferred: shouldPause
                    )
                )
                if shouldPause { break }
                progress?(results.filter { !$0.isDeferred }.count, stocks.count, snapshot.symbol)
                continue
            }

            progress?(results.filter { !$0.isDeferred }.count, stocks.count, snapshot.symbol)
        }

        return MarketDataStockSplitCatalogueSyncSummary(
            results: results,
            pendingCount: results.filter { $0.isDeferred }.count + max(0, stocks.count - results.count)
        )
    }
    private static func shouldPauseQueue(for error: Error) -> Bool {
        (error as? MarketDataProviderError)?.pausesCatalogueQueue == true
    }
}

private struct SplitStockSnapshot {
    let objectID: NSManagedObjectID
    let id: UUID
    let symbol: String
    let companyName: String
    let lastSyncedAt: Date?
}
