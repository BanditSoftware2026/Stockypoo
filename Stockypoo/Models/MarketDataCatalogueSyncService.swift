import Foundation
import CoreData

struct MarketDataCatalogueSyncItemResult {
    let stockID: UUID
    let symbol: String
    let companyName: String
    let syncSummary: MarketDataSyncSummary?
    let failureMessage: String?

    var succeeded: Bool {
        syncSummary != nil
    }
}

struct MarketDataCatalogueSyncSummary {
    let results: [MarketDataCatalogueSyncItemResult]

    var totalCount: Int { results.count }
    var succeededCount: Int { results.filter { $0.succeeded }.count }
    var failedCount: Int { results.filter { !$0.succeeded }.count }
    var importedCount: Int {
        results.reduce(0) { $0 + (($1.syncSummary?.imported.insertedCount ?? 0) + ($1.syncSummary?.imported.updatedCount ?? 0)) }
    }
    var updatedCount: Int {
        results.reduce(0) { $0 + ($1.syncSummary?.imported.updatedCount ?? 0) }
    }
}

/// Synchronises every active catalogue stock using the existing per-stock service.
///
/// Requests are deliberately processed one stock at a time. This keeps provider
/// usage predictable, avoids uncontrolled network concurrency and lets one
/// instrument fail without preventing the remaining catalogue from syncing.
/// The caller remains responsible for saving the managed object context.
struct MarketDataCatalogueSyncService {
    private let stockSyncService: MarketDataSyncService

    init(stockSyncService: MarketDataSyncService = MarketDataSyncService()) {
        self.stockSyncService = stockSyncService
    }

    func synchroniseActiveStocks(
        from startDate: Date,
        through endDate: Date,
        using provider: MarketDataProvider,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date(),
        progress: ((Int, Int, String) -> Void)? = nil
    ) async throws -> MarketDataCatalogueSyncSummary {

        guard startDate <= endDate else {
            throw MarketDataSyncError.invalidDateRange
        }

        let stocks = try await context.perform {

            let request: NSFetchRequest<Stock> = Stock.fetchRequest()

            request.predicate = NSPredicate(
                format: "%K == YES",
                #keyPath(Stock.isActive)
            )

            request.sortDescriptors = [
                NSSortDescriptor(
                    keyPath: \Stock.symbol,
                    ascending: true
                )
            ]

            return try context.fetch(request).compactMap { stock -> StockSnapshot? in
                guard let id = stock.id else { return nil }

                return StockSnapshot(
                    objectID: stock.objectID,
                    id: id,
                    symbol: stock.symbol ?? "",
                    companyName: stock.companyName ?? stock.symbol ?? "Unknown stock"
                )
            }
        }

        var results: [MarketDataCatalogueSyncItemResult] = []

        for (index, snapshot) in stocks.enumerated() {
            try Task.checkCancellation()

            do {
                let stock = try await context.perform {
                    try context.existingObject(with: snapshot.objectID) as? Stock
                }

                guard let stock = stock else {
                    throw MarketDataSyncError.missingStockIdentity
                }

                let summary = try await stockSyncService.synchronise(
                    stock: stock,
                    from: startDate,
                    through: endDate,
                    using: provider,
                    in: context,
                    fetchedAt: fetchedAt
                )

                results.append(
                    MarketDataCatalogueSyncItemResult(
                        stockID: snapshot.id,
                        symbol: snapshot.symbol,
                        companyName: snapshot.companyName,
                        syncSummary: summary,
                        failureMessage: nil
                    )
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                results.append(
                    MarketDataCatalogueSyncItemResult(
                        stockID: snapshot.id,
                        symbol: snapshot.symbol,
                        companyName: snapshot.companyName,
                        syncSummary: nil,
                        failureMessage: error.localizedDescription
                    )
                )
            }

            progress?(index + 1, stocks.count, snapshot.symbol)
        }

        return MarketDataCatalogueSyncSummary(results: results)
    }
}

private struct StockSnapshot {
    let objectID: NSManagedObjectID
    let id: UUID
    let symbol: String
    let companyName: String
}
