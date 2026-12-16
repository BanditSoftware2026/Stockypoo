import Foundation
import CoreData

struct MarketDataCatalogueRunItem<Summary> {
    let stockID: UUID
    let symbol: String
    let companyName: String
    let syncSummary: Summary?
    let failureMessage: String?
    let isDeferred: Bool

    var succeeded: Bool { syncSummary != nil }
}

struct MarketDataCatalogueRunSummary<Summary> {
    let results: [MarketDataCatalogueRunItem<Summary>]
    let pendingCount: Int

    var succeededCount: Int { results.filter { $0.succeeded }.count }
    var failedCount: Int {
        results.filter { !$0.succeeded && !$0.isDeferred }.count
    }
}

struct MarketDataCatalogueSyncItemResult {
    let stockID: UUID
    let symbol: String
    let companyName: String
    let syncSummary: MarketDataSyncSummary?
    let failureMessage: String?
    let isDeferred: Bool

    var succeeded: Bool { syncSummary != nil }
}

struct MarketDataCatalogueSyncSummary {
    let results: [MarketDataCatalogueSyncItemResult]
    let pendingCount: Int

    var totalCount: Int { results.filter { !$0.isDeferred }.count + pendingCount }
    var succeededCount: Int { results.filter { $0.succeeded }.count }
    var failedCount: Int { results.filter { !$0.succeeded && !$0.isDeferred }.count }
    var insertedOrUpdatedCount: Int {
        results.reduce(0) {
            $0 + (($1.syncSummary?.imported.insertedCount ?? 0)
                + ($1.syncSummary?.imported.updatedCount ?? 0))
        }
    }
    var updatedCount: Int {
        results.reduce(0) { $0 + ($1.syncSummary?.imported.updatedCount ?? 0) }
    }
}

/// Price catalogue adapter over the shared sequential catalogue runner.
struct MarketDataCatalogueSyncService {
    private let stockSyncService: MarketDataSyncService
    private let runner: MarketDataCatalogueSyncRunner

    init(
        stockSyncService: MarketDataSyncService = MarketDataSyncService(),
        runner: MarketDataCatalogueSyncRunner = MarketDataCatalogueSyncRunner()
    ) {
        self.stockSyncService = stockSyncService
        self.runner = runner
    }

    func synchroniseActiveStocks(
        from startDate: Date,
        through endDate: Date,
        using provider: MarketDataProvider,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date(),
        progress: ((Int, Int, String) -> Void)? = nil
    ) async throws -> MarketDataCatalogueSyncSummary {
        let run = try await runner.synchronise(
            from: startDate,
            through: endDate,
            providerIdentifier: provider.identifier,
            dataType: "prices",
            in: context,
            progress: progress
        ) { stock, stockContext in
            try await stockSyncService.synchronise(
                stock: stock,
                from: startDate,
                through: endDate,
                using: provider,
                in: stockContext,
                fetchedAt: fetchedAt
            )
        }

        return MarketDataCatalogueSyncSummary(
            results: run.results.map {
                MarketDataCatalogueSyncItemResult(
                    stockID: $0.stockID,
                    symbol: $0.symbol,
                    companyName: $0.companyName,
                    syncSummary: $0.syncSummary,
                    failureMessage: $0.failureMessage,
                    isDeferred: $0.isDeferred
                )
            },
            pendingCount: run.pendingCount
        )
    }
}


/// Shared sequential runner for price, dividend and split catalogue syncs.
///
/// Pass a dedicated background context. Each stock is processed in a child
/// context; successful changes and retry timestamps are checkpointed by saving
/// the parent context after each stock.
struct MarketDataCatalogueSyncRunner {
    func synchronise<Summary>(
        from startDate: Date,
        through endDate: Date,
        providerIdentifier: String,
        dataType: String,
        exchangeCodes: Set<String>? = nil,
        in context: NSManagedObjectContext,
        progress: ((Int, Int, String) -> Void)? = nil,
        sync: (Stock, NSManagedObjectContext) async throws -> Summary
    ) async throws -> MarketDataCatalogueRunSummary<Summary> {
        guard startDate <= endDate else {
            throw MarketDataSyncError.invalidDateRange
        }

        let coverageIdentifier = dataType == "prices"
            ? providerIdentifier
            : providerIdentifier + ":" + dataType
        let stocks = try await context.perform {
            let request: NSFetchRequest<Stock> = Stock.fetchRequest()
            if let exchangeCodes, !exchangeCodes.isEmpty {
                request.predicate = NSPredicate(
                    format: "%K == YES AND exchangeCode IN %@",
                    #keyPath(Stock.isActive),
                    Array(exchangeCodes)
                )
            } else {
                request.predicate = NSPredicate(format: "%K == YES", #keyPath(Stock.isActive))
            }
            let catalogueStocks = try context.fetch(request)
            try context.obtainPermanentIDs(for: catalogueStocks)

            let snapshots = try catalogueStocks.compactMap { stock -> CatalogueStockSnapshot? in
                guard let id = stock.id else { return nil }
                let state = try context.marketDataSyncState(
                    for: stock,
                    providerIdentifier: coverageIdentifier
                )
                return CatalogueStockSnapshot(
                    objectID: stock.objectID,
                    id: id,
                    symbol: stock.symbol ?? "",
                    companyName: stock.companyName ?? stock.symbol ?? "Unknown stock",
                    lastAttemptedAt: state?.lastAttemptedAt
                )
            }

            return snapshots.sorted {
                switch ($0.lastAttemptedAt, $1.lastAttemptedAt) {
                case (nil, nil): return $0.symbol < $1.symbol
                case (nil, _): return true
                case (_, nil): return false
                case let (left?, right?):
                    return left == right ? $0.symbol < $1.symbol : left < right
                }
            }
        }

        var results: [MarketDataCatalogueRunItem<Summary>] = []
        var processedCount = 0
        var latestAttemptDate = stocks.compactMap(\.lastAttemptedAt).max()

        for snapshot in stocks {
            try Task.checkCancellation()

            let stockContext = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            stockContext.parent = context
            stockContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

            let summary: Summary
            let now = Date()
            let attemptDate = latestAttemptDate.map {
                max(now, $0.addingTimeInterval(1.0))
            } ?? now
            latestAttemptDate = attemptDate
            do {
                let stock = try await stockContext.perform {
                    try stockContext.existingObject(with: snapshot.objectID) as? Stock
                }
                guard let stock else {
                    throw MarketDataSyncError.missingStockIdentity
                }
                summary = try await sync(stock, stockContext)

                try await stockContext.perform {
                    try markAttempt(
                        objectID: snapshot.objectID,
                        providerIdentifier: coverageIdentifier,
                        at: attemptDate,
                        in: stockContext
                    )
                    try stockContext.save()
                }
            } catch {
                await stockContext.perform { stockContext.rollback() }

                let nsError = error as NSError
                if error is CancellationError
                    || Task.isCancelled
                    || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) {
                    throw CancellationError()
                }

                let shouldPause = (error as? MarketDataProviderError)?.pausesCatalogueQueue == true
                if !shouldPause {
                    try await context.perform {
                        try markAttempt(
                            objectID: snapshot.objectID,
                            providerIdentifier: coverageIdentifier,
                            at: attemptDate,
                            in: context
                        )
                        if context.hasChanges { try context.save() }
                    }
                }

                results.append(MarketDataCatalogueRunItem(
                    stockID: snapshot.id,
                    symbol: snapshot.symbol,
                    companyName: snapshot.companyName,
                    syncSummary: nil,
                    failureMessage: error.localizedDescription,
                    isDeferred: shouldPause
                ))

                if shouldPause { break }
                processedCount += 1
                progress?(processedCount, stocks.count, snapshot.symbol)
                continue
            }

            do {
                try await context.perform {
                    if context.hasChanges { try context.save() }
                }
            } catch {
                await context.perform { context.rollback() }
                throw error
            }

            results.append(MarketDataCatalogueRunItem(
                stockID: snapshot.id,
                symbol: snapshot.symbol,
                companyName: snapshot.companyName,
                syncSummary: summary,
                failureMessage: nil,
                isDeferred: false
            ))
            processedCount += 1
            progress?(processedCount, stocks.count, snapshot.symbol)
        }

        let deferredCount = results.filter { $0.isDeferred }.count
        return MarketDataCatalogueRunSummary(
            results: results,
            pendingCount: deferredCount + max(0, stocks.count - results.count)
        )
    }

    private func markAttempt(
        objectID: NSManagedObjectID,
        providerIdentifier: String,
        at date: Date,
        in context: NSManagedObjectContext
    ) throws {
        let object = try? context.existingObject(with: objectID)
        guard let stock = object as? Stock else { return }

        let state = try context.marketDataSyncState(
            for: stock,
            providerIdentifier: providerIdentifier
        )
        if let state {
            state.lastAttemptedAt = date
        } else {
            let newState = MarketDataSyncState(context: context)
            newState.id = UUID()
            newState.stock = stock
            newState.providerIdentifier = providerIdentifier
            newState.lastAttemptedAt = date
        }
    }
}

private struct CatalogueStockSnapshot {
    let objectID: NSManagedObjectID
    let id: UUID
    let symbol: String
    let companyName: String
    let lastAttemptedAt: Date?
}
