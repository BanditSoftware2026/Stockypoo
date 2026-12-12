import Foundation
import CoreData

struct MarketDataStockSplitSyncSummary {
    let requestedRangeCount: Int
    let imported: MarketDataImportSummary
    let coveredFromDate: Date
    let coveredThroughDate: Date
}

/// Downloads, reconciles and caches stock splits independently from prices and dividends.
struct MarketDataStockSplitSyncService {
    private let importer: MarketDataImportService
    private let correctionLookbackDays: Int

    init(
        importer: MarketDataImportService = MarketDataImportService(),
        correctionLookbackDays: Int = 30
    ) {
        self.importer = importer
        self.correctionLookbackDays = max(0, correctionLookbackDays)
    }

    func synchronise(
        stock: Stock,
        from requestedStartDate: Date,
        through requestedEndDate: Date,
        using provider: MarketDataStockSplitProvider,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date()
    ) async throws -> MarketDataStockSplitSyncSummary {
        guard requestedStartDate <= requestedEndDate else {
            throw MarketDataSyncError.invalidDateRange
        }

        let stockObjectID = stock.objectID
        let coverageIdentifier = provider.identifier + ":splits"
        let key = "\(stock.objectID.uriRepresentation().absoluteString)|\(coverageIdentifier)"
        let token = try MarketDataSyncInFlightRegistry.acquire(key: key)
        defer { MarketDataSyncInFlightRegistry.release(token, for: key) }

        let setup = try await context.perform {
            guard let storedStock = try context.existingObject(with: stockObjectID) as? Stock,
                  let stockID = storedStock.id,
                  let symbol = storedStock.symbol, !symbol.isEmpty,
                  let exchangeCode = storedStock.exchangeCode, !exchangeCode.isEmpty,
                  let currencyCode = storedStock.currencyCode, !currencyCode.isEmpty else {
                throw MarketDataSyncError.missingStockIdentity
            }

            let instrument = MarketDataInstrument(
                stockID: stockID,
                symbol: symbol,
                exchangeCode: exchangeCode,
                currencyCode: currencyCode,
                providerInstrumentID: storedStock.providerInstrumentID ?? ""
            )
            let state = try context.marketDataSyncState(
                for: storedStock,
                providerIdentifier: coverageIdentifier
            )
            return (instrument, state?.coveredFromDate, state?.coveredThroughDate)
        }

        let ranges = MarketDataSyncCoveragePlanner.ranges(
            requestedStartDate: requestedStartDate,
            requestedEndDate: requestedEndDate,
            coveredFromDate: setup.1,
            coveredThroughDate: setup.2,
            asOf: fetchedAt,
            correctionLookbackDays: correctionLookbackDays
        )

        var downloaded: [MarketDataStockSplitEvent] = []
        for range in ranges {
            try Task.checkCancellation()
            downloaded.append(contentsOf: try await provider.fetchStockSplits(
                for: setup.0,
                from: range.start,
                through: range.end
            ))
        }

        guard MarketDataSyncInFlightRegistry.isCurrent(token, for: key) else {
            throw MarketDataSyncError.syncInvalidated
        }

        return try await context.perform {
            guard MarketDataSyncInFlightRegistry.isCurrent(token, for: key) else {
                throw MarketDataSyncError.syncInvalidated
            }
            guard let storedStock = try context.existingObject(with: stockObjectID) as? Stock else {
                throw MarketDataSyncError.missingStockIdentity
            }

            let imported = try importer.importStockSplitEvents(
                downloaded,
                for: storedStock,
                sourceIdentifier: provider.identifier,
                in: context,
                replacingRanges: ranges
            )

            let bounds = MarketDataSyncCoveragePlanner.coveredBounds(
                requestedStartDate: requestedStartDate,
                requestedEndDate: requestedEndDate,
                existingFrom: setup.1,
                existingThrough: setup.2,
                asOf: fetchedAt
            )

            if let bounds {
                if let state = try context.marketDataSyncState(
                    for: storedStock,
                    providerIdentifier: coverageIdentifier
                ) {
                    state.coveredFromDate = bounds.from
                    state.coveredThroughDate = bounds.through
                    state.lastSyncedAt = fetchedAt
                } else {
                    _ = MarketDataSyncState(
                        context: context,
                        stock: storedStock,
                        providerIdentifier: coverageIdentifier,
                        coveredFromDate: bounds.from,
                        coveredThroughDate: bounds.through,
                        lastSyncedAt: fetchedAt
                    )
                }
            }

            return MarketDataStockSplitSyncSummary(
                requestedRangeCount: ranges.count,
                imported: imported,
                coveredFromDate: bounds?.from ?? setup.1 ?? requestedStartDate,
                coveredThroughDate: bounds?.through ?? setup.2 ?? min(requestedEndDate, fetchedAt)
            )
        }
    }
}
