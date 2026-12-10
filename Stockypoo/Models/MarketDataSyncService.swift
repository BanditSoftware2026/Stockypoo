import Foundation
import CoreData

enum MarketDataSyncError: Error, LocalizedError {
    case invalidDateRange
    case missingStockIdentity

    var errorDescription: String? {
        switch self {
        case .invalidDateRange:
            return "The requested market-data start date must be on or before the end date."
        case .missingStockIdentity:
            return "The stock is missing information required by the market-data provider."
        }
    }
}

struct MarketDataSyncSummary {
    let requestedRangeCount: Int
    let imported: MarketDataImportSummary
    let coveredFromDate: Date
    let coveredThroughDate: Date
}

/// Coordinates provider downloads, import validation and persisted coverage.
///
/// Coverage records represent continuous date ranges successfully requested
/// from a provider, not a claim that every calendar day contains a trading
/// session. This avoids repeatedly requesting weekends and exchange holidays.
struct MarketDataSyncService {
    private let importer: MarketDataImportService
    private let correctionLookbackDays: Int

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    init(
        importer: MarketDataImportService = MarketDataImportService(),
        correctionLookbackDays: Int = 7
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
    ) async throws -> MarketDataSyncSummary {

        guard requestedStartDate <= requestedEndDate else {
            throw MarketDataSyncError.invalidDateRange
        }

        let stockObjectID = stock.objectID
        let providerIdentifier = provider.identifier

        // Read Core Data objects on their context queue, then carry only value
        // types across the provider's asynchronous network requests.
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

            let stateRequest = NSFetchRequest<MarketDataSyncState>(
                entityName: "MarketDataSyncState"
            )
            stateRequest.predicate = NSPredicate(
                format: "stock == %@ AND providerIdentifier == %@",
                storedStock,
                providerIdentifier
            )
            stateRequest.fetchLimit = 1

            let state = try context.fetch(stateRequest).first
            let coverage: CoverageSnapshot?

            if let from = state?.coveredFromDate,
               let through = state?.coveredThroughDate {
                coverage = CoverageSnapshot(from: from, through: through)
            } else {
                coverage = nil
            }

            return (instrument, coverage)
        }

        let ranges = fetchRanges(
            requestedStartDate: requestedStartDate,
            requestedEndDate: requestedEndDate,
            existingCoverage: setup.1
        )

        var downloadedPoints: [MarketDataPricePoint] = []

        for range in ranges {
            let points = try await provider.fetchDailyPrices(
                for: setup.0,
                from: range.start,
                through: range.end
            )
            downloadedPoints.append(contentsOf: points)
        }

        // Import only after every provider request succeeds. A failed later
        // request therefore cannot leave a partially imported historical range.
        return try await context.perform {
            guard let storedStock = try context.existingObject(with: stockObjectID) as? Stock else {
                throw MarketDataSyncError.missingStockIdentity
            }

            var importSummary = MarketDataImportSummary(
                insertedCount: 0,
                updatedCount: 0
            )

            if !downloadedPoints.isEmpty {
                importSummary = try importer.importDailyPrices(
                    downloadedPoints,
                    for: storedStock,
                    sourceIdentifier: providerIdentifier,
                    in: context,
                    fetchedAt: fetchedAt
                )
            }

            let stateRequest = NSFetchRequest<MarketDataSyncState>(
                entityName: "MarketDataSyncState"
            )
            stateRequest.predicate = NSPredicate(
                format: "stock == %@ AND providerIdentifier == %@",
                storedStock,
                providerIdentifier
            )
            stateRequest.fetchLimit = 1

            let state = try context.fetch(stateRequest).first
            let coveredFrom = min(
                state?.coveredFromDate ?? requestedStartDate,
                requestedStartDate
            )
            let coveredThrough = max(
                state?.coveredThroughDate ?? requestedEndDate,
                requestedEndDate
            )

            if !ranges.isEmpty {
                if let state = state {
                    state.coveredFromDate = coveredFrom
                    state.coveredThroughDate = coveredThrough
                    state.lastSyncedAt = fetchedAt
                } else {
                    _ = MarketDataSyncState(
                        context: context,
                        stock: storedStock,
                        providerIdentifier: providerIdentifier,
                        coveredFromDate: coveredFrom,
                        coveredThroughDate: coveredThrough,
                        lastSyncedAt: fetchedAt
                    )
                }
            }

            return MarketDataSyncSummary(
                requestedRangeCount: ranges.count,
                imported: importSummary,
                coveredFromDate: coveredFrom,
                coveredThroughDate: coveredThrough
            )
        }
    }

    private func fetchRanges(
        requestedStartDate: Date,
        requestedEndDate: Date,
        existingCoverage: CoverageSnapshot?
    ) -> [DateRange] {

        guard let coverage = existingCoverage else {
            return [DateRange(start: requestedStartDate, end: requestedEndDate)]
        }

        var ranges: [DateRange] = []

        // Extend backwards. If the newly requested range sits wholly before
        // existing coverage, include the intervening dates to keep coverage
        // continuous rather than incorrectly marking an unrequested gap covered.
        if requestedStartDate < coverage.from {
            // Fetch only the previously uncovered portion. If the requested
            // range ends before existing coverage, this also fills the gap
            // up to the existing boundary.
            ranges.append(
                DateRange(start: requestedStartDate, end: coverage.from)
            )
        }

        // Extend forwards, re-fetching a short overlap so providers can correct
        // recently published bars. If the requested start is beyond current
        // coverage, begin at the overlap to fill the gap between the two ranges.
        if requestedEndDate >= coverage.through {
            let overlapStart = utcCalendar.date(
                byAdding: .day,
                value: -correctionLookbackDays,
                to: coverage.through
            ) ?? coverage.through
            let start = requestedStartDate > coverage.through
                ? overlapStart
                : max(requestedStartDate, overlapStart)
            ranges.append(DateRange(start: start, end: requestedEndDate))
        }

        return merge(ranges)
    }

    private func merge(_ ranges: [DateRange]) -> [DateRange] {
        let sorted = ranges.sorted { $0.start < $1.start }
        guard var current = sorted.first else { return [] }

        var result: [DateRange] = []

        for next in sorted.dropFirst() {
            let dayAfterCurrent = utcCalendar.date(
                byAdding: .day,
                value: 1,
                to: current.end
            ) ?? current.end

            if next.start <= dayAfterCurrent {
                current = DateRange(
                    start: current.start,
                    end: max(current.end, next.end)
                )
            } else {
                result.append(current)
                current = next
            }
        }

        result.append(current)
        return result
    }
}

private struct CoverageSnapshot {
    let from: Date
    let through: Date
}

private struct DateRange {
    let start: Date
    let end: Date
}
