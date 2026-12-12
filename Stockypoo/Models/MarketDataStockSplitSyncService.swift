import Foundation
import CoreData

struct MarketDataStockSplitSyncSummary {
    let requestedRangeCount: Int
    let imported: MarketDataImportSummary
    let coveredFromDate: Date
    let coveredThroughDate: Date
}

/// Downloads and caches stock splits independently from dividend and price data.
struct MarketDataStockSplitSyncService {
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
        using provider: MarketDataStockSplitProvider,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date()
    ) async throws -> MarketDataStockSplitSyncSummary {
        guard requestedStartDate <= requestedEndDate else {
            throw MarketDataSyncError.invalidDateRange
        }

        let stockObjectID = stock.objectID
        let coverageIdentifier = provider.identifier + ":splits"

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
            let coverage: SplitCoverage?
            if let from = state?.coveredFromDate, let through = state?.coveredThroughDate {
                coverage = SplitCoverage(from: from, through: through)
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

        var downloaded: [MarketDataStockSplitEvent] = []
        for range in ranges {
            try Task.checkCancellation()
            downloaded.append(contentsOf: try await provider.fetchStockSplits(
                for: setup.0,
                from: range.start,
                through: range.end
            ))
        }

        return try await context.perform {
            guard let storedStock = try context.existingObject(with: stockObjectID) as? Stock else {
                throw MarketDataSyncError.missingStockIdentity
            }

            let imported = try importer.importStockSplitEvents(
                downloaded,
                for: storedStock,
                sourceIdentifier: provider.identifier,
                in: context
            )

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

            return MarketDataStockSplitSyncSummary(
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
        coverage: SplitCoverage?
    ) -> [SplitDateRange] {
        guard let coverage else {
            return [SplitDateRange(start: requestedStartDate, end: requestedEndDate)]
        }

        var ranges: [SplitDateRange] = []
        if requestedStartDate < coverage.from {
            ranges.append(SplitDateRange(start: requestedStartDate, end: coverage.from))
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
            ranges.append(SplitDateRange(start: start, end: requestedEndDate))
        }
        return ranges
    }
}

private struct SplitCoverage {
    let from: Date
    let through: Date
}

private struct SplitDateRange {
    let start: Date
    let end: Date
}
