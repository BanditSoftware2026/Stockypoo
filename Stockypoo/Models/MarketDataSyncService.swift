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
/// Coverage records represent date ranges successfully requested from a provider,
/// not a claim that every calendar day contains a trading session. This avoids
/// repeatedly requesting weekends and exchange holidays.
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

        guard let stockID = stock.id,
              let symbol = stock.symbol, !symbol.isEmpty,
              let exchangeCode = stock.exchangeCode, !exchangeCode.isEmpty,
              let currencyCode = stock.currencyCode, !currencyCode.isEmpty else {
            throw MarketDataSyncError.missingStockIdentity
        }

        let instrument = MarketDataInstrument(
            stockID: stockID,
            symbol: symbol,
            exchangeCode: exchangeCode,
            currencyCode: currencyCode,
            providerInstrumentID: stock.providerInstrumentID ?? ""
        )

        let stateRequest = NSFetchRequest<MarketDataSyncState>(
            entityName: "MarketDataSyncState"
        )
        stateRequest.predicate = NSPredicate(
            format: "stock == %@ AND providerIdentifier == %@",
            stock,
            provider.identifier
        )
        stateRequest.fetchLimit = 1

        let existingState = try context.fetch(stateRequest).first
        let ranges = try fetchRanges(
            requestedStartDate: requestedStartDate,
            requestedEndDate: requestedEndDate,
            existingState: existingState
        )

        var downloadedPoints: [MarketDataPricePoint] = []

        for range in ranges {
            let points = try await provider.fetchDailyPrices(
                for: instrument,
                from: range.start,
                through: range.end
            )
            downloadedPoints.append(contentsOf: points)
        }

        // Import only after every provider request succeeds. A failed later
        // request therefore cannot leave a partially imported historical range.
        var importSummary = MarketDataImportSummary(
            insertedCount: 0,
            updatedCount: 0
        )

        if !downloadedPoints.isEmpty {
            importSummary = try importer.importDailyPrices(
                downloadedPoints,
                for: stock,
                sourceIdentifier: provider.identifier,
                in: context,
                fetchedAt: fetchedAt
            )
        }

        let coveredFrom = min(
            existingState?.coveredFromDate ?? requestedStartDate,
            requestedStartDate
        )
        let coveredThrough = max(
            existingState?.coveredThroughDate ?? requestedEndDate,
            requestedEndDate
        )

        if let state = existingState {
            state.coveredFromDate = coveredFrom
            state.coveredThroughDate = coveredThrough
            state.lastSyncedAt = fetchedAt
        } else {
            _ = MarketDataSyncState(
                context: context,
                stock: stock,
                providerIdentifier: provider.identifier,
                coveredFromDate: coveredFrom,
                coveredThroughDate: coveredThrough,
                lastSyncedAt: fetchedAt
            )
        }

        return MarketDataSyncSummary(
            requestedRangeCount: ranges.count,
            imported: importSummary,
            coveredFromDate: coveredFrom,
            coveredThroughDate: coveredThrough
        )
    }

    private func fetchRanges(
        requestedStartDate: Date,
        requestedEndDate: Date,
        existingState: MarketDataSyncState?
    ) throws -> [DateRange] {

        guard let state = existingState,
              let coveredFrom = state.coveredFromDate,
              let coveredThrough = state.coveredThroughDate else {
            return [DateRange(start: requestedStartDate, end: requestedEndDate)]
        }

        var ranges: [DateRange] = []

        // Extend historical coverage backwards when an earlier start is requested.
        if requestedStartDate < coveredFrom {
            let end = min(requestedEndDate, coveredFrom)
            if requestedStartDate <= end {
                ranges.append(DateRange(start: requestedStartDate, end: end))
            }
        }

        // Extend forwards, deliberately re-fetching a short overlap so providers
        // can correct recently published bars without duplicating Core Data rows.
        if requestedEndDate >= coveredThrough {
            let overlapStart = utcCalendar.date(
                byAdding: .day,
                value: -correctionLookbackDays,
                to: coveredThrough
            ) ?? coveredThrough
            let start = max(requestedStartDate, overlapStart)
            if start <= requestedEndDate {
                ranges.append(DateRange(start: start, end: requestedEndDate))
            }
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

private struct DateRange {
    let start: Date
    let end: Date
}
