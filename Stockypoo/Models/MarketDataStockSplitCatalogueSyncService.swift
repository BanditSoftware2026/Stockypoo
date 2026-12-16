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
        results.reduce(0) { $0 + ($1.syncSummary?.imported.totalCount ?? 0) }
    }

    var downloadedEventCount: Int {
        results.reduce(0) { $0 + ($1.syncSummary?.downloadedEventCount ?? 0) }
    }

    var symbolsWithNoEvents: [String] {
        results.compactMap {
            guard let summary = $0.syncSummary,
                  summary.requestedRangeCount > 0,
                  summary.downloadedEventCount == 0 else { return nil }
            return $0.symbol
        }
    }
    var deletedCount: Int {
        results.reduce(0) { $0 + ($1.syncSummary?.imported.deletedCount ?? 0) }
    }
    
}

/// Stock split catalogue adapter over the shared runner.
struct MarketDataStockSplitCatalogueSyncService {
    private let stockSyncService: MarketDataStockSplitSyncService
    private let runner: MarketDataCatalogueSyncRunner

    init(
        stockSyncService: MarketDataStockSplitSyncService = MarketDataStockSplitSyncService(),
        runner: MarketDataCatalogueSyncRunner = MarketDataCatalogueSyncRunner()
    ) {
        self.stockSyncService = stockSyncService
        self.runner = runner
    }

    func synchroniseActiveStocks(
        from startDate: Date,
        through endDate: Date,
        using provider: MarketDataStockSplitProvider,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date(),
        progress: ((Int, Int, String) -> Void)? = nil
    ) async throws -> MarketDataStockSplitCatalogueSyncSummary {
        let run = try await runner.synchronise(
            from: startDate,
            through: endDate,
            providerIdentifier: provider.identifier,
            dataType: "splits",
            exchangeCodes: provider.identifier == "london-strategic-edge" ? ["LSE", "AIM"] : nil,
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

        return MarketDataStockSplitCatalogueSyncSummary(
            results: run.results.map {
                MarketDataStockSplitCatalogueSyncItemResult(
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
