import Foundation
import CoreData

enum MarketDataSyncError: Error, LocalizedError {
    case invalidDateRange
    case missingStockIdentity
    case syncAlreadyInProgress
    case syncInvalidated
    case delisted

    var errorDescription: String? {
        switch self {
        case .delisted:
            return "This investment is delisted, so its price is no longer updated."
        case .invalidDateRange:
            return "The requested market-data start date must be on or before the end date."
        case .missingStockIdentity:
            return "The stock is missing information required by the market-data provider."
        case .syncAlreadyInProgress:
            return "A synchronisation for this investment and data type is already running."
        case .syncInvalidated:
            return "This synchronisation was invalidated because the market-data store was reset."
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

    /// `stock` must belong to `context`. For a stock from another context,
    /// use the `stockID:` form.
    func synchronise(
        stock: Stock,
        from requestedStartDate: Date,
        through requestedEndDate: Date,
        using provider: MarketDataProvider,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date(),
        refetchingRecent: Bool = false
    ) async throws -> MarketDataSyncSummary {
        let stockID = await context.perform { stock.objectID }
        return try await synchronise(
            stockID: stockID,
            from: requestedStartDate,
            through: requestedEndDate,
            using: provider,
            in: context,
            fetchedAt: fetchedAt,
            refetchingRecent: refetchingRecent
        )
    }

    /// Use this form when the stock belongs to a different context.
    func synchronise(
        stockID stockObjectID: NSManagedObjectID,
        from requestedStartDate: Date,
        through requestedEndDate: Date,
        using provider: MarketDataProvider,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date(),
        refetchingRecent: Bool = false
    ) async throws -> MarketDataSyncSummary {

        guard requestedStartDate <= requestedEndDate else {
            throw MarketDataSyncError.invalidDateRange
        }

        let providerIdentifier = provider.identifier
        let quotaIdentifier = provider.requestQuotaIdentifier
        let syncKey = "prices:\(providerIdentifier):\(stockObjectID.uriRepresentation().absoluteString)"
        let syncToken = try MarketDataSyncInFlightRegistry.acquire(key: syncKey)
        defer { MarketDataSyncInFlightRegistry.release(syncToken, for: syncKey) }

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
            // Checked here so that every price import is covered.
            guard !storedStock.isDelisted else { throw MarketDataSyncError.delisted }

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
                providerIdentifier: providerIdentifier
            )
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
            existingCoverage: setup.1,
            refetchingRecent: refetchingRecent
        )

        var downloadedPoints: [MarketDataPricePoint] = []

        for range in ranges {
            let points: [MarketDataPricePoint]
            do {
                points = try await provider.fetchDailyPrices(
                    for: setup.0,
                    from: range.start,
                    through: range.end
                )
            } catch let error as MarketDataProviderError {
                await ProviderRequestGate.shared.record(error, for: quotaIdentifier, dailyQuotaResetDate: provider.dailyQuotaResetDate(after: Date()))
                throw error
            }
            downloadedPoints.append(contentsOf: points)
        }

        // Import only after every provider request succeeds. A failed later
        // request therefore cannot leave a partially imported historical range.
        guard MarketDataSyncInFlightRegistry.isCurrent(syncToken, for: syncKey) else {
            throw MarketDataSyncError.syncInvalidated
        }
        return try await context.perform {
            try MarketDataSyncInFlightRegistry.performIfCurrent(syncToken, for: syncKey) {
            guard let storedStock = try context.existingObject(with: stockObjectID) as? Stock else {
                throw MarketDataSyncError.missingStockIdentity
            }

            let state = try context.marketDataSyncState(
                for: storedStock,
                providerIdentifier: providerIdentifier
            )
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
    }

    private func fetchRanges(
        requestedStartDate: Date,
        requestedEndDate: Date,
        existingCoverage: CoverageSnapshot?,
        refetchingRecent: Bool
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
        if requestedEndDate > coverage.through {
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

        // An explicit refresh picks up corrections even when already covered.
        if refetchingRecent {
            let recentStart = utcCalendar.date(
                byAdding: .day,
                value: -correctionLookbackDays,
                to: requestedEndDate
            ) ?? requestedEndDate
            ranges.append(DateRange(
                start: max(requestedStartDate, recentStart),
                end: requestedEndDate
            ))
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


/// Inclusive UTC date range requested from a market-data provider.
struct MarketDataDateRange: Equatable {
    let start: Date
    let end: Date
}

/// Plans missing historical ranges, a rolling correction window, and an
/// always-refreshed future range. Future dates are deliberately never treated
/// as permanently covered because providers can announce events later.
enum MarketDataSyncCoveragePlanner {

    /// Full-history corporate-action endpoints are cached for 24 hours once
    /// the requested historical range is fully covered.
    static func isFreshlyCovered(
        requestedStartDate: Date,
        requestedEndDate: Date,
        coveredFromDate: Date?,
        coveredThroughDate: Date?,
        lastSyncedAt: Date?,
        asOf: Date,
        cacheDuration: TimeInterval = 7 * 24 * 60 * 60
    ) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = calendar.startOfDay(for: asOf)
        let historicalEnd = min(requestedEndDate, today)

        guard requestedEndDate <= today,
              let coveredFromDate,
              let coveredThroughDate,
              let lastSyncedAt,
              coveredFromDate <= requestedStartDate,
              coveredThroughDate >= historicalEnd else {
            return false
        }

        let age = asOf.timeIntervalSince(lastSyncedAt)
        return age >= 0 && age < cacheDuration
    }

    static func ranges(
        requestedStartDate: Date,
        requestedEndDate: Date,
        coveredFromDate: Date?,
        coveredThroughDate: Date?,
        asOf: Date = Date(),
        correctionLookbackDays: Int
    ) -> [MarketDataDateRange] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let today = calendar.startOfDay(for: asOf)
        let historicalEnd = min(requestedEndDate, today)
        let safeCoveredFrom = coveredFromDate.flatMap { $0 <= today ? $0 : nil }
        let safeCoveredThrough = coveredThroughDate.map { min($0, today) }
        var ranges: [MarketDataDateRange] = []

        if requestedStartDate <= historicalEnd {
            guard let coveredFromDate = safeCoveredFrom,
                  let coveredThroughDate = safeCoveredThrough else {
                ranges.append(MarketDataDateRange(
                    start: requestedStartDate,
                    end: historicalEnd
                ))
                return appendFutureRange(
                    to: ranges,
                    requestedStartDate: requestedStartDate,
                    requestedEndDate: requestedEndDate,
                    today: today,
                    calendar: calendar
                )
            }

            if requestedStartDate < coveredFromDate {
                // Fill through the existing lower boundary so the single
                // coverage interval remains genuinely continuous.
                ranges.append(MarketDataDateRange(
                    start: requestedStartDate,
                    end: coveredFromDate
                ))
            }

            if historicalEnd > coveredThroughDate {
                let overlapStart = calendar.date(
                    byAdding: .day,
                    value: -max(0, correctionLookbackDays),
                    to: coveredThroughDate
                ) ?? coveredThroughDate
                let start = requestedStartDate > coveredThroughDate
                    ? overlapStart
                    : max(requestedStartDate, overlapStart)
                ranges.append(MarketDataDateRange(
                    start: start,
                    end: historicalEnd
                ))
            }

            // Refresh recent history even when the requested range is already
            // covered, so provider corrections are not missed.
            let correctionAnchor = min(requestedEndDate, today)
            let correctionStart = calendar.date(
                byAdding: .day,
                value: -max(0, correctionLookbackDays),
                to: correctionAnchor
            ) ?? correctionAnchor
            let start = max(requestedStartDate, correctionStart)
            if start <= historicalEnd {
                ranges.append(MarketDataDateRange(start: start, end: historicalEnd))
            }
        }

        return appendFutureRange(
            to: merge(ranges, calendar: calendar),
            requestedStartDate: requestedStartDate,
            requestedEndDate: requestedEndDate,
            today: today,
            calendar: calendar
        )
    }

    static func coveredBounds(
        requestedStartDate: Date,
        requestedEndDate: Date,
        existingFrom: Date?,
        existingThrough: Date?,
        asOf: Date = Date()
    ) -> (from: Date, through: Date)? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = calendar.startOfDay(for: asOf)
        let historicalEnd = min(requestedEndDate, today)
        guard requestedStartDate <= historicalEnd else { return nil }
        let safeExistingFrom = existingFrom.flatMap { $0 <= today ? $0 : nil }
        let safeExistingThrough = existingThrough.map { min($0, today) }
        return (
            min(safeExistingFrom ?? requestedStartDate, requestedStartDate),
            max(safeExistingThrough ?? historicalEnd, historicalEnd)
        )
    }

    private static func appendFutureRange(
        to historicalRanges: [MarketDataDateRange],
        requestedStartDate: Date,
        requestedEndDate: Date,
        today: Date,
        calendar: Calendar
    ) -> [MarketDataDateRange] {
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else {
            return historicalRanges
        }
        let futureStart = max(requestedStartDate, tomorrow)
        guard futureStart <= requestedEndDate else { return historicalRanges }
        return historicalRanges + [MarketDataDateRange(
            start: futureStart,
            end: requestedEndDate
        )]
    }

    private static func merge(
        _ ranges: [MarketDataDateRange],
        calendar: Calendar
    ) -> [MarketDataDateRange] {
        let sorted = ranges.sorted { $0.start < $1.start }
        guard var current = sorted.first else { return [] }
        var result: [MarketDataDateRange] = []

        for next in sorted.dropFirst() {
            let nextDay = calendar.date(byAdding: .day, value: 1, to: current.end) ?? current.end
            if next.start <= nextDay {
                current = MarketDataDateRange(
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

/// Shared fetch helper keeps dividend, split and price coverage lookups aligned.
extension NSManagedObjectContext {
    func marketDataSyncState(
        for stock: Stock,
        providerIdentifier: String
    ) throws -> MarketDataSyncState? {
        let request: NSFetchRequest<MarketDataSyncState> = MarketDataSyncState.fetchRequest()
        request.predicate = NSPredicate(
            format: "stock == %@ AND providerIdentifier == %@",
            stock,
            providerIdentifier
        )
        request.fetchLimit = 1
        return try fetch(request).first
    }
}

/// A synchronous lease prevents overlapping async sync operations for the same
/// stock/data stream. The token also lets a store reset invalidate in-flight work.
enum MarketDataSyncInFlightRegistry {
    private static let lock = NSLock()
    private static var active: [String: UUID] = [:]

    static func acquire(key: String) throws -> UUID {
        lock.lock()
        defer { lock.unlock() }
        guard active[key] == nil else {
            throw MarketDataSyncError.syncAlreadyInProgress
        }
        let token = UUID()
        active[key] = token
        return token
    }

    static func isCurrent(_ token: UUID, for key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return active[key] == token
    }

    static func release(_ token: UUID, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        guard active[key] == token else { return }
        active.removeValue(forKey: key)
    }

    static func performIfCurrent<T>(
        _ token: UUID,
        for key: String,
        operation: () throws -> T
    ) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard active[key] == token else {
            throw MarketDataSyncError.syncInvalidated
        }
        return try operation()
    }

    /// Call immediately before resetting/replacing the persistent store.
    static func invalidateAll() {
        lock.lock()
        defer { lock.unlock() }
        active.removeAll()
    }
}
