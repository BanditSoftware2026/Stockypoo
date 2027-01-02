import Foundation
import CoreData

enum StockListingEventType: String {
    case tickerChange
    case delisting
}

extension Stock {
    private var listingHistory: [StockListingEvent] {
        (listingEvents as? Set<StockListingEvent>).map(Array.init) ?? []
    }

    var delistingDate: Date? {
        listingHistory
            .first { $0.typeRawValue == StockListingEventType.delisting.rawValue }?
            .effectiveDate
    }

    var isDelisted: Bool { delistingDate != nil }

    /// Data before a ticker change belongs to the old listing, so an import
    /// under the new ticker must not add to it or overwrite it.
    func predatesTickerChange(_ date: Date) -> Bool {
        latestTickerChangeDate.map { date < $0 } ?? false
    }

    var latestTickerChangeDate: Date? {
        listingHistory
            .filter { $0.typeRawValue == StockListingEventType.tickerChange.rawValue }
            .compactMap(\.effectiveDate)
            .max()
    }
}

enum StockListingChangeError: LocalizedError, Equatable {
    case futureDate
    case invalidSymbol
    case symbolInUse
    case instrumentNotFound
    case alreadyDelisted
    case notActive
    case beforeEarlierChange
    case tradesAfterDelisting
    case notLatestChange

    var errorDescription: String? {
        switch self {
        case .futureDate: return "Record the change on or after the day it takes effect."
        case .invalidSymbol: return "Enter a new ticker that differs from the current one."
        case .instrumentNotFound: return "London Strategic Edge has no matching ticker in this market and currency."
        case .symbolInUse: return "Another investment in this market already uses that ticker."
        case .notActive: return "Only an investment in the active catalogue can be delisted."
        case .alreadyDelisted: return "This investment is already delisted."
        case .beforeEarlierChange: return "The date must be after the previous ticker change."
        case .tradesAfterDelisting: return "There are purchases on or after this date. Check the delisting date."
        case .notLatestChange: return "Remove this investment's later changes first."
        }
    }
}

/// Records manual ticker changes and delistings. Holdings and history stay
/// attached to the same Stock, so quantities, cash and tax are unaffected.
struct StockListingChangeService {
    var localCalendar: Calendar = .current

    /// The provider's listing for a new ticker. A different quote currency is
    /// refused because stored prices and holdings assume the current one.
    static func match(
        for symbol: String,
        currencyCode: String,
        in instruments: [LondonStrategicEdgeInstrument]
    ) -> LondonStrategicEdgeInstrument? {
        func unit(_ code: String) -> String {
            let upper = code.uppercased()
            return LondonStrategicEdgeInstrument.isSterling(upper) ? CurrencyCode.gbp : upper
        }
        let wanted = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        return instruments.first {
            $0.isActive
                && $0.symbol.caseInsensitiveCompare(wanted) == .orderedSame
                && unit($0.currencyCode) == unit(currencyCode)
        }
    }

    func changeTicker(
        of stock: Stock,
        to newSymbol: String,
        providerInstrumentID: String,
        companyName: String = "",
        effectiveDate: Date,
        in context: NSManagedObjectContext
    ) throws {
        let symbol = newSymbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let date = try validatedDate(effectiveDate, for: stock)
        guard !symbol.isEmpty, symbol != stock.symbol?.uppercased() else {
            throw StockListingChangeError.invalidSymbol
        }
        guard try !isSymbolTaken(symbol, excluding: stock, in: context) else {
            throw StockListingChangeError.symbolInUse
        }

        let event = makeEvent(.tickerChange, for: stock, on: date, in: context)
        event.newSymbol = symbol
        stock.symbol = symbol
        let name = companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { stock.companyName = name }
        stock.providerInstrumentID = providerInstrumentID
        resetCoverage(of: stock, in: context)
        try save(context)
    }

    /// Stops purchases and price updates. Existing holdings can still be sold.
    func delist(_ stock: Stock, effectiveDate: Date, in context: NSManagedObjectContext) throws {
        let date = try validatedDate(effectiveDate, for: stock)
        // Undo restores an active stock, so only an active one can be delisted.
        guard stock.isActive else { throw StockListingChangeError.notActive }
        let trades: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
        trades.predicate = NSPredicate(
            format: "stock == %@ AND executedAt >= %@ AND statusRawValue == %@ AND tradeTypeRawValue == %@",
            stock, date as NSDate, TransactionStatus.completed.rawValue, TradeType.buy.rawValue
        )
        guard try context.count(for: trades) == 0 else {
            throw StockListingChangeError.tradesAfterDelisting
        }

        _ = makeEvent(.delisting, for: stock, on: date, in: context)
        stock.isActive = false
        stock.isWatchlisted = false
        try save(context)
    }

    /// Undoes the most recent change for a stock.
    func remove(_ event: StockListingEvent, in context: NSManagedObjectContext) throws {
        guard let stock = event.stock, let date = event.effectiveDate else { return }
        let others = (stock.listingEvents as? Set<StockListingEvent> ?? []).subtracting([event])
        // A delisting is always last: nothing can be recorded after it.
        let isLatest = event.typeRawValue == StockListingEventType.delisting.rawValue
            || others.allSatisfy {
                $0.typeRawValue != StockListingEventType.delisting.rawValue
                    && ($0.effectiveDate ?? .distantPast) < date
            }
        guard isLatest else { throw StockListingChangeError.notLatestChange }

        if event.typeRawValue == StockListingEventType.delisting.rawValue {
            stock.isActive = true
            stock.isWatchlisted = event.wasWatchlisted
        } else if let oldSymbol = event.oldSymbol {
            guard try !isSymbolTaken(oldSymbol, excluding: stock, in: context) else {
                throw StockListingChangeError.symbolInUse
            }
            stock.symbol = oldSymbol
            stock.companyName = event.oldCompanyName ?? stock.companyName
            stock.providerInstrumentID = event.oldProviderInstrumentID ?? ""
            resetCoverage(of: stock, in: context)
        }
        event.stock = nil
        context.delete(event)
        try save(context)
    }

    /// Coverage describes what was downloaded for the previous ticker, so the
    /// next sync must request it all again. Imports still protect older data.
    private func resetCoverage(of stock: Stock, in context: NSManagedObjectContext) {
        let states = stock.marketDataSyncStates as? Set<MarketDataSyncState> ?? []
        states.forEach(context.delete)
    }

    private func validatedDate(_ selected: Date, for stock: Stock) throws -> Date {
        guard !stock.isDelisted else { throw StockListingChangeError.alreadyDelisted }
        let date = UTCDateBoundary.localCalendarDayAsUTC(for: selected, localCalendar: localCalendar)
        let today = UTCDateBoundary.localCalendarDayAsUTC(for: Date(), localCalendar: localCalendar)
        guard date <= today else { throw StockListingChangeError.futureDate }
        if let previous = stock.latestTickerChangeDate, date <= previous {
            throw StockListingChangeError.beforeEarlierChange
        }
        return date
    }

    private func isSymbolTaken(
        _ symbol: String,
        excluding stock: Stock,
        in context: NSManagedObjectContext
    ) throws -> Bool {
        let request: NSFetchRequest<Stock> = Stock.fetchRequest()
        request.predicate = NSPredicate(format: "symbol ==[c] %@ AND SELF != %@", symbol, stock)
        return try context.fetch(request).contains {
            $0.londonStrategicEdgeMarket == stock.londonStrategicEdgeMarket
        }
    }

    private func makeEvent(
        _ type: StockListingEventType,
        for stock: Stock,
        on date: Date,
        in context: NSManagedObjectContext
    ) -> StockListingEvent {
        let event = StockListingEvent(context: context)
        event.id = UUID()
        event.typeRawValue = type.rawValue
        event.effectiveDate = date
        event.oldSymbol = stock.symbol
        event.oldCompanyName = stock.companyName
        event.oldProviderInstrumentID = stock.providerInstrumentID
        event.wasWatchlisted = stock.isWatchlisted
        event.stock = stock
        return event
    }

    private func save(_ context: NSManagedObjectContext) throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }
}