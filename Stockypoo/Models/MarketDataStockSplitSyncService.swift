import Foundation
import CoreData

struct MarketDataStockSplitSyncSummary {
    let requestedRangeCount: Int
    let downloadedEventCount: Int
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
        let key = "splits:\(coverageIdentifier):\(stock.objectID.uriRepresentation().absoluteString)"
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
                providerInstrumentID: storedStock.providerInstrumentID ?? "",
                marketCode: storedStock.londonStrategicEdgeMarket?.rawValue
            )
            let state = try context.marketDataSyncState(
                for: storedStock,
                providerIdentifier: coverageIdentifier
            )
            return (
                instrument,
                state?.coveredFromDate,
                state?.coveredThroughDate,
                state?.lastSyncedAt
            )
        }

        let isCached = provider is MarketDataFullHistoryCorporateActionsProvider &&
            MarketDataSyncCoveragePlanner.isFreshlyCovered(
                requestedStartDate: requestedStartDate,
                requestedEndDate: requestedEndDate,
                coveredFromDate: setup.1,
                coveredThroughDate: setup.2,
                lastSyncedAt: setup.3,
                asOf: fetchedAt
            )

        let ranges = isCached ? [] : MarketDataSyncCoveragePlanner.ranges(
            requestedStartDate: requestedStartDate,
            requestedEndDate: requestedEndDate,
            coveredFromDate: setup.1,
            coveredThroughDate: setup.2,
            asOf: fetchedAt,
            correctionLookbackDays: correctionLookbackDays
        )

        let providerRanges: [MarketDataDateRange]
        if provider is MarketDataFullHistoryCorporateActionsProvider,
           let firstDate = ranges.map(\.start).min(),
           let lastDate = ranges.map(\.end).max() {
            providerRanges = [MarketDataDateRange(start: firstDate, end: lastDate)]
        } else {
            providerRanges = ranges
        }

        var downloaded: [MarketDataStockSplitEvent] = []
        for range in providerRanges {
            try Task.checkCancellation()
            let splits: [MarketDataStockSplitEvent]
            do {
                splits = try await provider.fetchStockSplits(
                    for: setup.0,
                    from: range.start,
                    through: range.end
                )
            } catch let error as MarketDataProviderError {
                await ProviderRequestGate.shared.record(error, for: provider.requestQuotaIdentifier, dailyQuotaResetDate: provider.dailyQuotaResetDate(after: Date()))
                throw error
            }
            downloaded.append(contentsOf: splits)
        }

        guard MarketDataSyncInFlightRegistry.isCurrent(token, for: key) else {
            throw MarketDataSyncError.syncInvalidated
        }

        return try await context.perform {
            try MarketDataSyncInFlightRegistry.performIfCurrent(token, for: key) {
                guard let storedStock = try context.existingObject(with: stockObjectID) as? Stock else {
                    throw MarketDataSyncError.missingStockIdentity
                }

                let state = try context.marketDataSyncState(
                    for: storedStock,
                    providerIdentifier: coverageIdentifier
                )
                let imported = try importer.importStockSplitEvents(
                    downloaded,
                    for: storedStock,
                    sourceIdentifier: provider.identifier,
                    in: context,
                    replacingRanges: ranges
                )

                // Rebuild each portfolio's stored Holding projection from the
                // immutable trades plus the reconciled split history. Re-running
                // this after a refresh or correction cannot apply a split twice.
                _ = try HoldingPositionProjectionService().synchronise(
                    for: storedStock,
                    in: context
                )

                let bounds = MarketDataSyncCoveragePlanner.coveredBounds(
                    requestedStartDate: requestedStartDate,
                    requestedEndDate: requestedEndDate,
                    existingFrom: setup.1,
                    existingThrough: setup.2,
                    asOf: fetchedAt
                )

                if !ranges.isEmpty, let bounds {
                    if let state {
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
                    requestedRangeCount: providerRanges.count,
                    downloadedEventCount: downloaded.count,
                    imported: imported,
                    coveredFromDate: bounds?.from ?? setup.1 ?? requestedStartDate,
                    coveredThroughDate: bounds?.through ?? setup.2 ?? min(requestedEndDate, fetchedAt)
                )
            }
        }
    }
}
