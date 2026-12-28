import Foundation
import CoreData

/// Converts a UTC calendar date into the exclusive boundary after that day.
/// This lets date-only market data include records whose timestamps are later
/// than midnight on the valuation date.
enum UTCDateBoundary {
    private static let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }()

    static func startOfDay(for date: Date) -> Date {
        calendar.startOfDay(for: date)
    }

    /// Converts the calendar date selected in the user's local time zone
    /// into a stable UTC-midnight date-only value.
    static func localCalendarDayAsUTC(
        for date: Date,
        localCalendar: Calendar = .current
    ) -> Date {
        let components = localCalendar.dateComponents([.year, .month, .day], from: date)
        return calendar.date(from: components)!
    }

    static func endExclusive(for date: Date) -> Date {
        calendar.date(byAdding: .day, value: 1, to: startOfDay(for: date))!
    }
}

// Market data is kept separate from simulated portfolio transactions.
// Provider-specific import code can create or update these records later.

extension DailyPriceBar {
    convenience init(
        context: NSManagedObjectContext,
        stock: Stock,
        tradingDate: Date,
        openPrice: Decimal,
        highPrice: Decimal,
        lowPrice: Decimal,
        closePrice: Decimal,
        adjustedClosePrice: Decimal? = nil,
        volume: Int64 = 0,
        currencyCode: String,
        sourceIdentifier: String,
        fetchedAt: Date = Date()
    ) {
        self.init(context: context)
        id = UUID()
        self.stock = stock
        self.tradingDate = tradingDate
        self.openPrice = NSDecimalNumber(decimal: openPrice)
        self.highPrice = NSDecimalNumber(decimal: highPrice)
        self.lowPrice = NSDecimalNumber(decimal: lowPrice)
        self.closePrice = NSDecimalNumber(decimal: closePrice)
        self.adjustedClosePrice = adjustedClosePrice.map {
            NSDecimalNumber(decimal: $0)
        }
        self.volume = volume
        self.currencyCode = currencyCode
        self.sourceIdentifier = sourceIdentifier
        self.fetchedAt = fetchedAt
    }
}

extension MarketDividendEvent {
    convenience init(
        context: NSManagedObjectContext,
        stock: Stock,
        exDate: Date,
        amountPerShare: Decimal,
        currencyCode: String,
        paymentDate: Date? = nil,
        recordDate: Date? = nil,
        eventTypeRawValue: String = "cash",
        dividendType: String? = nil,
        frequency: Int? = nil,
        sourceIdentifier: String
    ) {
        self.init(context: context)
        id = UUID()
        self.stock = stock
        self.exDate = exDate
        self.amountPerShare = NSDecimalNumber(decimal: amountPerShare)
        self.currencyCode = currencyCode
        self.paymentDate = paymentDate
        self.recordDate = recordDate
        self.eventTypeRawValue = eventTypeRawValue
        setValue(dividendType, forKey: "dividendType")
        setValue(frequency.map { NSNumber(value: $0) }, forKey: "frequency")
        self.sourceIdentifier = sourceIdentifier
    }
}

extension StockSplitEvent {
    convenience init(
        context: NSManagedObjectContext,
        stock: Stock,
        effectiveDate: Date,
        numerator: Decimal,
        denominator: Decimal,
        sourceIdentifier: String
    ) {
        self.init(context: context)
        id = UUID()
        self.stock = stock
        self.effectiveDate = effectiveDate
        self.numerator = NSDecimalNumber(decimal: numerator)
        self.denominator = NSDecimalNumber(decimal: denominator)
        self.sourceIdentifier = sourceIdentifier
    }
}

extension StockSplitEvent {
    var actionType: StockSplitActionType {
        let old = denominator?.decimalValue ?? .zero
        let ratio = old > .zero ? (numerator?.decimalValue ?? .zero) / old : 1
        return StockSplitActionType(providerValue: actionTypeRawValue, ratio: ratio)
    }
}

extension ExchangeRate {
    // Direction is explicit: 1 unit of baseCurrencyCode equals rate units
    // of quoteCurrencyCode on rateDate.
    convenience init(
        context: NSManagedObjectContext,
        rateDate: Date,
        baseCurrencyCode: String,
        quoteCurrencyCode: String,
        rate: Decimal,
        sourceIdentifier: String,
        fetchedAt: Date = Date()
    ) {
        self.init(context: context)
        id = UUID()
        // Persist rate dates at UTC midnight so BST/GMT offsets cannot
        // move an intended calendar date onto the previous UTC day.
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        self.rateDate = utcCalendar.startOfDay(for: rateDate)
        self.baseCurrencyCode = baseCurrencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.quoteCurrencyCode = quoteCurrencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.rate = NSDecimalNumber(decimal: rate)
        self.sourceIdentifier = sourceIdentifier
        self.fetchedAt = fetchedAt
    }
}
