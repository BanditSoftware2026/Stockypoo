import Foundation
import CoreData

struct MarketDataExchangeRateSyncSummary {
    let requestedRangeCount: Int
    let importedCount: Int
    let updatedCount: Int
    let firstRateDate: Date?
    let lastRateDate: Date?
}

/// Downloads and stores the daily USD/GBP history used by portfolio valuations.
/// LSE's GBP/USD bid close is inverted by the provider adapter into USD/GBP.
struct MarketDataExchangeRateSyncService {
    private let correctionLookbackDays: Int
    private let chunkLengthDays: Int

    init(correctionLookbackDays: Int = 7, chunkLengthDays: Int = 365) {
        self.correctionLookbackDays = max(0, correctionLookbackDays)
        self.chunkLengthDays = max(1, chunkLengthDays)
    }

    func synchronise(
        from requestedStartDate: Date,
        through requestedEndDate: Date,
        using provider: MarketDataExchangeRateProvider,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date()
    ) async throws -> MarketDataExchangeRateSyncSummary {
        guard requestedStartDate <= requestedEndDate else {
            throw MarketDataSyncError.invalidDateRange
        }

        let startDate = Self.utcStartOfDay(for: requestedStartDate)
        let endDate = Self.utcStartOfDay(for: requestedEndDate)
        let inFlightKey = "exchangeRates:\(provider.identifier):USD:GBP"
        let token = try MarketDataSyncInFlightRegistry.acquire(key: inFlightKey)
        defer { MarketDataSyncInFlightRegistry.release(token, for: inFlightKey) }

        let storedBounds = try await context.perform {
            let request = NSFetchRequest<ExchangeRate>(entityName: "ExchangeRate")
            request.predicate = NSPredicate(
                format: "baseCurrencyCode ==[c] %@ AND quoteCurrencyCode ==[c] %@ AND sourceIdentifier == %@",
                "USD",
                "GBP",
                provider.identifier
            )
            request.sortDescriptors = [
                NSSortDescriptor(key: "rateDate", ascending: true)
            ]
            let rates = try context.fetch(request)
            return (
                rates.compactMap(\.rateDate).min(),
                rates.compactMap(\.rateDate).max()
            )
        }

        let earliestExpectedRateDate = Self.calendar.date(
            byAdding: .day,
            value: 7,
            to: startDate
        ) ?? startDate
        let effectiveStartDate: Date
        if let earliest = storedBounds.0,
           earliestExpectedRateDate >= earliest,
           let latest = storedBounds.1 {
            let requestedRangeIsHistorical = latest > endDate
                && Self.calendar.date(
                    byAdding: .day,
                    value: correctionLookbackDays,
                    to: endDate
                ).map { latest > $0 } == true
            effectiveStartDate = requestedRangeIsHistorical
                ? startDate
                : max(
                    startDate,
                    Self.calendar.date(
                        byAdding: .day,
                        value: -correctionLookbackDays,
                        to: latest
                    ) ?? startDate
                )
        } else {
            // No completed historical catalogue exists yet, or its first
            // stored rate is too far after the requested beginning.
            effectiveStartDate = startDate
        }

        guard effectiveStartDate <= endDate else {
            return MarketDataExchangeRateSyncSummary(
                requestedRangeCount: 0,
                importedCount: 0,
                updatedCount: 0,
                firstRateDate: storedBounds.0,
                lastRateDate: storedBounds.1
            )
        }

        var importedCount = 0
        var updatedCount = 0
        var firstRateDate: Date?
        var lastRateDate: Date?
        var chunkStart = effectiveStartDate
        var requestedRangeCount = 0

        while chunkStart <= endDate {
            try Task.checkCancellation()

            let proposedEnd = Self.calendar.date(
                byAdding: .day,
                value: chunkLengthDays - 1,
                to: chunkStart
            ) ?? endDate
            let chunkEnd = min(proposedEnd, endDate)

            let points = try await provider.fetchDailyExchangeRates(
                from: chunkStart,
                through: chunkEnd
            )
            try Task.checkCancellation()

            let result = try await context.perform {
                try MarketDataSyncInFlightRegistry.performIfCurrent(token, for: inFlightKey) {
                let dayAfterChunk = Self.calendar.date(
                    byAdding: .day,
                    value: 1,
                    to: chunkEnd
                ) ?? chunkEnd

                let request = NSFetchRequest<ExchangeRate>(entityName: "ExchangeRate")
                request.predicate = NSPredicate(
                    format: "baseCurrencyCode ==[c] %@ AND quoteCurrencyCode ==[c] %@ AND rateDate >= %@ AND rateDate < %@",
                    "USD",
                    "GBP",
                    chunkStart as NSDate,
                    dayAfterChunk as NSDate
                )
                let existingRates = try context.fetch(request)
                let grouped = Dictionary(grouping: existingRates) {
                    Self.utcStartOfDay(for: $0.rateDate ?? .distantPast)
                }

                var byDate: [Date: ExchangeRate] = [:]
                for (date, matches) in grouped {
                    byDate[date] = matches.first
                }

                var cleanedDates = Set<Date>()
                var inserted = 0
                var updated = 0
                var dates: [Date] = []

                for point in points {
                    let rateDate = Self.utcStartOfDay(for: point.rateDate)
                    guard point.baseCurrencyCode.uppercased() == "USD",
                          point.quoteCurrencyCode.uppercased() == "GBP",
                          point.rate > .zero,
                          rateDate >= chunkStart,
                          rateDate <= chunkEnd else {
                        continue
                    }

                    if cleanedDates.insert(rateDate).inserted,
                       let matches = grouped[rateDate] {
                        for duplicate in matches.dropFirst() {
                            context.delete(duplicate)
                        }
                    }

                    let rate: ExchangeRate
                    if let existing = byDate[rateDate] {
                        rate = existing
                        updated += 1
                    } else {
                        rate = ExchangeRate(
                            context: context,
                            rateDate: rateDate,
                            baseCurrencyCode: "USD",
                            quoteCurrencyCode: "GBP",
                            rate: point.rate,
                            sourceIdentifier: provider.identifier,
                            fetchedAt: fetchedAt
                        )
                        byDate[rateDate] = rate
                        inserted += 1
                    }

                    rate.rate = NSDecimalNumber(decimal: point.rate)
                    rate.rateDate = rateDate
                    rate.baseCurrencyCode = "USD"
                    rate.quoteCurrencyCode = "GBP"
                    rate.sourceIdentifier = provider.identifier
                    rate.fetchedAt = fetchedAt
                    dates.append(rateDate)
                }

                if context.hasChanges {
                    try context.save()
                }

                return (inserted, updated, dates.min(), dates.max())
                }
            }

            importedCount += result.0
            updatedCount += result.1
            if let first = result.2 {
                firstRateDate = min(firstRateDate ?? first, first)
            }
            if let last = result.3 {
                lastRateDate = max(lastRateDate ?? last, last)
            }

            requestedRangeCount += 1
            guard let nextStart = Self.calendar.date(
                byAdding: .day,
                value: 1,
                to: chunkEnd
            ), nextStart > chunkStart else {
                break
            }
            chunkStart = nextStart
        }

        return MarketDataExchangeRateSyncSummary(
            requestedRangeCount: requestedRangeCount,
            importedCount: importedCount,
            updatedCount: updatedCount,
            firstRateDate: firstRateDate ?? storedBounds.0,
            lastRateDate: lastRateDate ?? storedBounds.1
        )
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private static func utcStartOfDay(for date: Date) -> Date {
        calendar.startOfDay(for: date)
    }
}
