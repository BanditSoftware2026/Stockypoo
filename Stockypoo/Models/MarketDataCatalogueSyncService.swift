import Foundation
import CoreData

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
    var importedCount: Int {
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
            fetchedAt: fetchedAt,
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
