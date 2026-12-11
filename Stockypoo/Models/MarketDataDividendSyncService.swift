import Foundation
import CoreData

/// Summary of one stock's dividend-event synchronisation.
struct MarketDataDividendSyncSummary {
    let requestedRangeCount: Int
    let imported: MarketDataImportSummary
    let coveredFromDate: Date
    let coveredThroughDate: Date
}

/// Downloads, validates and imports dividend events for one stock.
///
/// Dividend coverage is stored in MarketDataSyncState using a namespaced
/// provider identifier. This keeps dividend coverage independent from price
/// coverage without adding another Core Data entity.
struct MarketDataDividendSyncService {
    private let importer: MarketDataImportService
    private let correctionLookbackDays: Int

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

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
        using provider: MarketDataProvider,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date()
    ) async throws -> MarketDataDividendSyncSummary {

        guard requestedStartDate <= requestedEndDate else {
            throw MarketDataSyncError.invalidDateRange
        }

        let stockObjectID = stock.objectID
        let coverageIdentifier = provider.identifier + ":dividends"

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

            let request = NSFetchRequest<MarketDataSyncState>(entityName: "MarketDataSyncState")
            request.predicate = NSPredicate(
                format: "stock == %@ AND providerIdentifier == %@",
                storedStock,
                coverageIdentifier
            )
            request.fetchLimit = 1

            let state = try context.fetch(request).first
            let coverage: DividendCoverage?

            if let from = state?.coveredFromDate,
               let through = state?.coveredThroughDate {
                coverage = DividendCoverage(from: from, through: through)
            } else {
                coverage = nil
            }

            return (instrument, coverage)
        }

        let ranges = fetchRanges(
            requestedStartDate: requestedStartDate,
            requestedEndDate: requestedEndDate,
            coverage: setup.1
        )

        var downloadedEvents: [MarketDataDividendEvent] = []

        for range in ranges {
            try Task.checkCancellation()
            let events = try await provider.fetchDividendEvents(
                for: setup.0,
                from: range.start,
                through: range.end
            )
            downloadedEvents.append(contentsOf: events)
        }

        return try await context.perform {
            guard let storedStock = try context.existingObject(with: stockObjectID) as? Stock else {
                throw MarketDataSyncError.missingStockIdentity
            }

            let imported: MarketDataImportSummary
            if downloadedEvents.isEmpty {
                imported = MarketDataImportSummary(insertedCount: 0, updatedCount: 0)
            } else {
                imported = try importer.importDividendEvents(
                    downloadedEvents,
                    for: storedStock,
                    sourceIdentifier: provider.identifier,
                    in: context
                )
            }

            let request = NSFetchRequest<MarketDataSyncState>(entityName: "MarketDataSyncState")
            request.predicate = NSPredicate(
                format: "stock == %@ AND providerIdentifier == %@",
                storedStock,
                coverageIdentifier
            )
            request.fetchLimit = 1

            let state = try context.fetch(request).first
            let coveredFrom = min(state?.coveredFromDate ?? requestedStartDate, requestedStartDate)
            let coveredThrough = max(state?.coveredThroughDate ?? requestedEndDate, requestedEndDate)

            if !ranges.isEmpty {
                if let state {
                    state.coveredFromDate = coveredFrom
                    state.coveredThroughDate = coveredThrough
                    state.lastSyncedAt = fetchedAt
                } else {
                    _ = MarketDataSyncState(
                        context: context,
                        stock: storedStock,
                        providerIdentifier: coverageIdentifier,
                        coveredFromDate: coveredFrom,
                        coveredThroughDate: coveredThrough,
                        lastSyncedAt: fetchedAt
                    )
                }
            }

            return MarketDataDividendSyncSummary(
                requestedRangeCount: ranges.count,
                imported: imported,
                coveredFromDate: coveredFrom,
                coveredThroughDate: coveredThrough
            )
        }
    }

    private func fetchRanges(
        requestedStartDate: Date,
        requestedEndDate: Date,
        coverage: DividendCoverage?
    ) -> [DividendDateRange] {

        guard let coverage else {
            return [DividendDateRange(start: requestedStartDate, end: requestedEndDate)]
        }

        var ranges: [DividendDateRange] = []

        if requestedStartDate < coverage.from {
            ranges.append(DividendDateRange(start: requestedStartDate, end: coverage.from))
        }

        if requestedEndDate > coverage.through {
            let overlapStart = utcCalendar.date(
                byAdding: .day,
                value: -correctionLookbackDays,
                to: coverage.through
            ) ?? coverage.through
            let start = requestedStartDate > coverage.through
                ? overlapStart
                : max(requestedStartDate, overlapStart)
            ranges.append(DividendDateRange(start: start, end: requestedEndDate))
        }

        return ranges
    }
}

private struct DividendCoverage {
    let from: Date
    let through: Date
}

private struct DividendDateRange {
    let start: Date
    let end: Date
}
