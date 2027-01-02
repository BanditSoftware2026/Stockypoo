import Foundation
import CoreData

/// Validation failures found before market data is written to Core Data.
enum MarketDataImportError: Error, LocalizedError {
    case missingSourceIdentifier
    case missingStockCurrency
    case currencyMismatch(expected: String, received: String)
    case tradingDateNotNormalized(Date)
    case duplicateTradingDate(Date)
    case nonPositivePrice(field: String, date: Date)
    case inconsistentOHLC(date: Date)
    case negativeVolume(date: Date)
    case dividendDateNotNormalized(field: String, date: Date)
    case duplicateDividendEvent(exDate: Date, eventType: String)
    case nonPositiveDividendAmount(date: Date)
    case missingDividendCurrency
    case invalidDividendEventType
    case splitDateNotNormalized(Date)
    case duplicateStockSplit(Date)
    case invalidStockSplitRatio(Date)

    var errorDescription: String? {
        switch self {
        case .missingSourceIdentifier:
            return "The market-data source identifier is missing."
        case .missingStockCurrency:
            return "The stock does not have a currency code."
        case let .currencyMismatch(expected, received):
            return "Expected prices in \(expected), but received \(received)."
        case let .tradingDateNotNormalized(date):
            return "The trading date is not normalized to midnight UTC: \(date)."
        case let .duplicateTradingDate(date):
            return "The import contains more than one price for \(date)."
        case let .nonPositivePrice(field, date):
            return "\(field) must be greater than zero for \(date)."
        case let .inconsistentOHLC(date):
            return "The open, high, low and close prices are inconsistent for \(date)."
        case let .negativeVolume(date):
            return "Trading volume cannot be negative for \(date)."
        case let .dividendDateNotNormalized(field, date):
            return "\(field) is not normalized to midnight UTC: \(date)."
        case let .duplicateDividendEvent(exDate, eventType):
            return "The import contains duplicate dividend events for \(exDate) (\(eventType))."
        case let .nonPositiveDividendAmount(date):
            return "The dividend amount must be greater than zero for \(date)."
        case .missingDividendCurrency:
            return "The dividend currency code is missing."
        case .invalidDividendEventType:
            return "The dividend event type is missing."
        case .splitDateNotNormalized(let date):
            return "The stock split effective date is not normalized to midnight UTC: \(date)."
        case .duplicateStockSplit(let date):
            return "The import contains more than one stock split for \(date)."
        case .invalidStockSplitRatio(let date):
            return "The stock split ratio must contain positive numerator and denominator values for \(date)."
        }
    }
}

/// Counts the records created and refreshed by one import operation.
struct MarketDataImportSummary {
    let insertedCount: Int
    let updatedCount: Int
    let deletedCount: Int

    init(insertedCount: Int, updatedCount: Int, deletedCount: Int = 0) {
        self.insertedCount = insertedCount
        self.updatedCount = updatedCount
        self.deletedCount = deletedCount
    }

    var totalCount: Int {
        insertedCount + updatedCount
    }
}

/// Validates normalized daily prices and upserts them into the supplied context.
///
/// A price bar is identified by its stock and exchange trading date. Re-importing
/// a date updates that bar, allowing a provider's later correction to replace
/// the earlier value without creating a duplicate.
///
/// This service deliberately does not save the context. The caller controls
/// the Core Data transaction and decides when to save.
struct MarketDataImportService {

    func importDailyPrices(
        _ points: [MarketDataPricePoint],
        for stock: Stock,
        sourceIdentifier: String,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date()
    ) throws -> MarketDataImportSummary {

        let source = sourceIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else {
            throw MarketDataImportError.missingSourceIdentifier
        }

        guard let stockCurrency = stock.currencyCode?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !stockCurrency.isEmpty else {
            throw MarketDataImportError.missingStockCurrency
        }

        try validate(points, expectedCurrencyCode: stockCurrency)

        // If every imported quote is in pence, retain that unit on the
        // instrument as well so later syncs can use it when metadata is absent.
        if !points.isEmpty && points.allSatisfy({
            MarketDataCurrencyCode.normalized($0.currencyCode) == CurrencyCode.gbx
        }) {
            stock.currencyCode = CurrencyCode.gbx
        }

        guard let earliestDate = points.map(\.tradingDate).min(),
              let latestDate = points.map(\.tradingDate).max() else {
            return MarketDataImportSummary(insertedCount: 0, updatedCount: 0)
        }

        let request: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        request.predicate = NSPredicate(
            format: "stock == %@ AND tradingDate >= %@ AND tradingDate <= %@",
            stock,
            earliestDate as NSDate,
            latestDate as NSDate
        )

        let existingBars = try context.fetch(request)
        var barsByDate: [Date: DailyPriceBar] = [:]

        for bar in existingBars {
            if let date = bar.tradingDate {
                barsByDate[date] = bar
            }
        }

        var insertedCount = 0
        var updatedCount = 0

        for point in points.sorted(by: { $0.tradingDate < $1.tradingDate }) {
            let bar: DailyPriceBar

            if let existingBar = barsByDate[point.tradingDate] {
                // Keep what the old ticker recorded. Missing days are still
                // filled, so that backdated trades can be priced.
                if stock.predatesTickerChange(point.tradingDate) { continue }
                bar = existingBar
                updatedCount += 1
            } else {
                bar = DailyPriceBar(context: context)
                bar.id = UUID()
                bar.stock = stock
                bar.tradingDate = point.tradingDate
                insertedCount += 1
                barsByDate[point.tradingDate] = bar
            }

            bar.openPrice = NSDecimalNumber(decimal: point.openPrice)
            bar.highPrice = NSDecimalNumber(decimal: point.highPrice)
            bar.lowPrice = NSDecimalNumber(decimal: point.lowPrice)
            bar.closePrice = NSDecimalNumber(decimal: point.closePrice)
            bar.adjustedClosePrice = point.adjustedClosePrice.map {
                NSDecimalNumber(decimal: $0)
            }
            bar.volume = point.volume
            bar.currencyCode = MarketDataCurrencyCode.normalized(point.currencyCode)
            bar.sourceIdentifier = source
            bar.fetchedAt = fetchedAt
        }

        return MarketDataImportSummary(
            insertedCount: insertedCount,
            updatedCount: updatedCount
        )
    }

    /// Validates normalized dividend events and upserts them into the supplied context.
    ///
    /// An event is identified by its stock, ex-date, event type and currency.
    /// The amount and optional dates are refreshed on re-import so provider
    /// corrections do not create duplicate events.
    ///
    /// This service deliberately does not save the context. The caller controls
    /// the Core Data transaction and decides when to save.
    func importDividendEvents(
        _ events: [MarketDataDividendEvent],
        for stock: Stock,
        sourceIdentifier: String,
        in context: NSManagedObjectContext,
        replacingRanges: [MarketDataDateRange] = []
    ) throws -> MarketDataImportSummary {

        let source = sourceIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else {
            throw MarketDataImportError.missingSourceIdentifier
        }

        guard let stockCurrency = stock.currencyCode?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !stockCurrency.isEmpty else {
            throw MarketDataImportError.missingStockCurrency
        }

        try validateDividendEvents(events)

        let earliestDate = events.map(\.exDate).min()
        let latestDate = events.map(\.exDate).max()
        let existingEvents: [MarketDividendEvent]

        if let earliestDate, let latestDate {
            let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
            request.predicate = NSPredicate(
                format: "stock == %@ AND exDate >= %@ AND exDate <= %@",
                stock,
                earliestDate as NSDate,
                latestDate as NSDate
            )
            existingEvents = try context.fetch(request)
        } else {
            existingEvents = []
        }
        var staleEvents: [MarketDividendEvent] = []
        for range in replacingRanges {
            let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
            request.predicate = NSPredicate(
                format: "stock == %@ AND sourceIdentifier == %@ AND exDate >= %@ AND exDate <= %@",
                stock,
                source,
                range.start as NSDate,
                range.end as NSDate
            )
            staleEvents.append(contentsOf: try context.fetch(request))
        }

        var eventsByKey: [DividendEventKey: MarketDividendEvent] = [:]

        for event in existingEvents {
            guard let exDate = event.exDate else { continue }
            let key = DividendEventKey(
                exDate: exDate,
                eventTypeRawValue: event.eventTypeRawValue ?? "cash",
                currencyCode: MarketDataCurrencyCode.normalized(event.currencyCode ?? ""),
                sourceIdentifier: event.sourceIdentifier ?? ""
            )
            eventsByKey[key] = event
        }

        var insertedCount = 0
        var updatedCount = 0

        // Before a ticker change, a stored day is kept as it is. Only days
        // with nothing stored are filled, whatever the source or currency.
        let keptDates = Set(existingEvents.compactMap(\.exDate).filter(stock.predatesTickerChange))

        for dividend in events.sorted(by: { $0.exDate < $1.exDate }) {
            if keptDates.contains(dividend.exDate) { continue }
            let key = DividendEventKey(
                exDate: dividend.exDate,
                eventTypeRawValue: dividend.eventTypeRawValue,
                currencyCode: MarketDataCurrencyCode.normalized(dividend.currencyCode),
                sourceIdentifier: source
            )
            let event: MarketDividendEvent

            if let existingEvent = eventsByKey[key] {
                event = existingEvent
                updatedCount += 1
            } else {
                event = MarketDividendEvent(context: context)
                event.id = UUID()
                event.stock = stock
                event.exDate = dividend.exDate
                insertedCount += 1
                eventsByKey[key] = event
            }

            event.amountPerShare = NSDecimalNumber(decimal: dividend.amountPerShare)
            event.currencyCode = MarketDataCurrencyCode.normalized(dividend.currencyCode)
            event.paymentDate = dividend.paymentDate
            event.recordDate = dividend.recordDate
            event.eventTypeRawValue = dividend.eventTypeRawValue
            event.setValue(dividend.dividendType, forKey: "dividendType")
            event.setValue(dividend.frequency.map { NSNumber(value: $0) }, forKey: "frequency")
            event.sourceIdentifier = source
        }

        let incomingKeys = Set(events.map {
            DividendEventKey(
                exDate: $0.exDate,
                eventTypeRawValue: $0.eventTypeRawValue,
                currencyCode: MarketDataCurrencyCode.normalized($0.currencyCode),
                sourceIdentifier: source
            )
        })
        // An empty response is ambiguous: it may mean no events, but it can
        // also result from a provider returning an incomplete payload. Never
        // erase cached events unless at least one event confirms the response.
        var deletedCount = 0
        for stored in staleEvents where !events.isEmpty {
            guard let exDate = stored.exDate else { continue }
            // A new ticker may not carry the old ticker's history.
            if let changed = stock.latestTickerChangeDate, exDate < changed { continue }
            let key = DividendEventKey(
                exDate: exDate,
                eventTypeRawValue: stored.eventTypeRawValue ?? "cash",
                currencyCode: MarketDataCurrencyCode.normalized(stored.currencyCode ?? ""),
                sourceIdentifier: stored.sourceIdentifier ?? ""
            )
            if !incomingKeys.contains(key) {
                context.delete(stored)
                deletedCount += 1
            }
        }

        return MarketDataImportSummary(
            insertedCount: insertedCount,
            updatedCount: updatedCount,
            deletedCount: deletedCount
        )
    }

    /// Validates and upserts stock split events by stock and effective date.
    func importStockSplitEvents(
        _ events: [MarketDataStockSplitEvent],
        for stock: Stock,
        sourceIdentifier: String,
        in context: NSManagedObjectContext,
        replacingRanges: [MarketDataDateRange] = []
    ) throws -> MarketDataImportSummary {
        let source = sourceIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else {
            throw MarketDataImportError.missingSourceIdentifier
        }

        var seenDates = Set<Date>()
        for event in events {
            guard isMidnightUTC(event.effectiveDate) else {
                throw MarketDataImportError.splitDateNotNormalized(event.effectiveDate)
            }
            guard seenDates.insert(event.effectiveDate).inserted else {
                throw MarketDataImportError.duplicateStockSplit(event.effectiveDate)
            }
            guard event.numerator > .zero, event.denominator > .zero else {
                throw MarketDataImportError.invalidStockSplitRatio(event.effectiveDate)
            }
        }

        let earliestDate = events.map(\.effectiveDate).min()
        let latestDate = events.map(\.effectiveDate).max()
        let existing: [StockSplitEvent]

        if let earliestDate, let latestDate {
            let request: NSFetchRequest<StockSplitEvent> = StockSplitEvent.fetchRequest()
            request.predicate = NSPredicate(
                format: "stock == %@ AND sourceIdentifier == %@ AND effectiveDate >= %@ AND effectiveDate <= %@",
                stock,
                source,
                earliestDate as NSDate,
                latestDate as NSDate
            )
            existing = try context.fetch(request)
        } else {
            existing = []
        }
        var staleEvents: [StockSplitEvent] = []
        for range in replacingRanges {
            let request: NSFetchRequest<StockSplitEvent> = StockSplitEvent.fetchRequest()
            request.predicate = NSPredicate(
                format: "stock == %@ AND sourceIdentifier == %@ AND effectiveDate >= %@ AND effectiveDate <= %@",
                stock,
                source,
                range.start as NSDate,
                range.end as NSDate
            )
            staleEvents.append(contentsOf: try context.fetch(request))
        }

        var byDate: [Date: StockSplitEvent] = [:]
        for event in existing {
            if let date = event.effectiveDate {
                byDate[date] = event
            }
        }

        // A hand-entered split wins over a synced copy of it. Applying both
        // would multiply the share count twice.
        let manualDates = try ManualStockSplitService.dates(for: stock, in: context)

        // Before a ticker change, a stored split is kept as it is. Adding a
        // second copy of it would multiply the share count twice.
        let keptDates = (stock.stockSplitEvents as? Set<StockSplitEvent> ?? [])
            .compactMap(\.effectiveDate)
            .filter(stock.predatesTickerChange)

        var inserted = 0
        var updated = 0
        for split in events.sorted(by: { $0.effectiveDate < $1.effectiveDate }) {
            if manualDates.contains(where: {
                ManualStockSplitService.isSameSplit($0, split.effectiveDate)
            }) {
                continue
            }
            if stock.predatesTickerChange(split.effectiveDate),
               keptDates.contains(where: {
                   ManualStockSplitService.isSameSplit($0, split.effectiveDate)
               }) {
                continue
            }
            let stored: StockSplitEvent
            if let existing = byDate[split.effectiveDate] {
                stored = existing
                updated += 1
            } else {
                stored = StockSplitEvent(context: context)
                stored.id = UUID()
                stored.stock = stock
                stored.effectiveDate = split.effectiveDate
                inserted += 1
                byDate[split.effectiveDate] = stored
            }

            stored.numerator = NSDecimalNumber(decimal: split.numerator)
            stored.denominator = NSDecimalNumber(decimal: split.denominator)
            // A source without labels must not erase one already stored.
            if let actionType = split.actionTypeRawValue {
                stored.actionTypeRawValue = actionType
            }
            stored.sourceIdentifier = source
        }

        let incomingDates = Set(events.map(\.effectiveDate))
        // Keep cached split history when a provider returns an empty response.
        var deleted = 0
        for stored in staleEvents where !events.isEmpty {
            guard let date = stored.effectiveDate else { continue }
            if let changed = stock.latestTickerChangeDate, date < changed { continue }
            if !incomingDates.contains(date) {
                context.delete(stored)
                deleted += 1
            }
        }

        return MarketDataImportSummary(
            insertedCount: inserted,
            updatedCount: updated,
            deletedCount: deleted
        )
    }

    private func validateDividendEvents(
        _ events: [MarketDataDividendEvent]
    ) throws {

        var seenKeys = Set<DividendEventKey>()

        for event in events {
            let receivedCurrency = MarketDataCurrencyCode.normalized(event.currencyCode)

            guard !receivedCurrency.isEmpty else {
                throw MarketDataImportError.missingDividendCurrency
            }

            // Dividend denomination may differ from the share's quote currency.
            // Payment calculation converts it to GBP using historical FX.

            guard !event.eventTypeRawValue
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MarketDataImportError.invalidDividendEventType
            }

            guard isMidnightUTC(event.exDate) else {
                throw MarketDataImportError.dividendDateNotNormalized(
                    field: "Ex-date",
                    date: event.exDate
                )
            }

            if let paymentDate = event.paymentDate,
               !isMidnightUTC(paymentDate) {
                throw MarketDataImportError.dividendDateNotNormalized(
                    field: "Payment date",
                    date: paymentDate
                )
            }

            if let recordDate = event.recordDate,
               !isMidnightUTC(recordDate) {
                throw MarketDataImportError.dividendDateNotNormalized(
                    field: "Record date",
                    date: recordDate
                )
            }

            guard event.amountPerShare > .zero else {
                throw MarketDataImportError.nonPositiveDividendAmount(date: event.exDate)
            }

            let key = DividendEventKey(
                exDate: event.exDate,
                eventTypeRawValue: event.eventTypeRawValue,
                currencyCode: receivedCurrency,
                sourceIdentifier: ""
            )
            guard seenKeys.insert(key).inserted else {
                throw MarketDataImportError.duplicateDividendEvent(
                    exDate: event.exDate,
                    eventType: event.eventTypeRawValue
                )
            }
        }
    }

    private struct DividendEventKey: Hashable {
        let exDate: Date
        let eventTypeRawValue: String
        let currencyCode: String
        let sourceIdentifier: String
    }

    private func validate(
        _ points: [MarketDataPricePoint],
        expectedCurrencyCode: String
    ) throws {

        let expectedCurrency = MarketDataCurrencyCode.normalized(expectedCurrencyCode)
        var seenDates = Set<Date>()

        for point in points {
            let receivedCurrency = point.currencyCode
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let normalizedReceivedCurrency = MarketDataCurrencyCode.normalized(receivedCurrency)
            let isGBPQuoteUnitDifference = [expectedCurrency, normalizedReceivedCurrency].sorted() == [CurrencyCode.gbp, CurrencyCode.gbx]

            guard normalizedReceivedCurrency == expectedCurrency || isGBPQuoteUnitDifference else {
                throw MarketDataImportError.currencyMismatch(
                    expected: expectedCurrency,
                    received: receivedCurrency
                )
            }

            guard isMidnightUTC(point.tradingDate) else {
                throw MarketDataImportError.tradingDateNotNormalized(point.tradingDate)
            }

            guard seenDates.insert(point.tradingDate).inserted else {
                throw MarketDataImportError.duplicateTradingDate(point.tradingDate)
            }

            let prices: [(String, Decimal)] = [
                ("Open", point.openPrice),
                ("High", point.highPrice),
                ("Low", point.lowPrice),
                ("Close", point.closePrice)
            ]

            for (field, price) in prices where price <= .zero {
                throw MarketDataImportError.nonPositivePrice(
                    field: field,
                    date: point.tradingDate
                )
            }

            if let adjustedClose = point.adjustedClosePrice,
               adjustedClose <= .zero {
                throw MarketDataImportError.nonPositivePrice(
                    field: "Adjusted close",
                    date: point.tradingDate
                )
            }

            guard point.highPrice >= point.openPrice,
                  point.highPrice >= point.closePrice,
                  point.highPrice >= point.lowPrice,
                  point.lowPrice <= point.openPrice,
                  point.lowPrice <= point.closePrice else {
                throw MarketDataImportError.inconsistentOHLC(date: point.tradingDate)
            }

            guard point.volume >= 0 else {
                throw MarketDataImportError.negativeVolume(date: point.tradingDate)
            }
        }
    }

    private func isMidnightUTC(_ date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let components = calendar.dateComponents(
            [.hour, .minute, .second, .nanosecond],
            from: date
        )

        return components.hour == 0
            && components.minute == 0
            && components.second == 0
            && (components.nanosecond ?? 0) == 0
    }
}

enum ManualStockSplitError: LocalizedError, Equatable {
    case invalidRatio
    case alreadyExists

    var errorDescription: String? {
        switch self {
        case .invalidRatio: return "Enter two different numbers greater than zero."
        case .alreadyExists: return "This stock already has a split on or near that date."
        }
    }
}

/// Stores a stock split typed in by the user.
struct ManualStockSplitService {
    static let sourceIdentifier = "manual"

    /// Sources can disagree by a few days on a split's effective date.
    static func isSameSplit(_ first: Date, _ second: Date) -> Bool {
        abs(first.timeIntervalSince(second)) <= 3 * 86_400
    }

    static func dates(for stock: Stock, in context: NSManagedObjectContext) throws -> [Date] {
        let request: NSFetchRequest<StockSplitEvent> = StockSplitEvent.fetchRequest()
        request.predicate = NSPredicate(
            format: "stock == %@ AND sourceIdentifier == %@",
            stock, sourceIdentifier
        )
        return try context.fetch(request).compactMap { $0.effectiveDate }
    }

    /// The caller is responsible for saving.
    func add(
        stock: Stock,
        effectiveDate: Date,
        newShares: Decimal,
        oldShares: Decimal,
        in context: NSManagedObjectContext
    ) throws {
        guard newShares > .zero, oldShares > .zero, newShares != oldShares else {
            throw ManualStockSplitError.invalidRatio
        }
        let day = ManualDividendService.utcDay(effectiveDate)

        let request: NSFetchRequest<StockSplitEvent> = StockSplitEvent.fetchRequest()
        request.predicate = NSPredicate(format: "stock == %@", stock)
        let existing = try context.fetch(request).compactMap { $0.effectiveDate }
        guard !existing.contains(where: { Self.isSameSplit($0, day) }) else {
            throw ManualStockSplitError.alreadyExists
        }

        let split = StockSplitEvent(context: context)
        split.id = UUID()
        split.stock = stock
        split.effectiveDate = day
        split.numerator = NSDecimalNumber(decimal: newShares)
        split.denominator = NSDecimalNumber(decimal: oldShares)
        split.sourceIdentifier = Self.sourceIdentifier
    }
}
