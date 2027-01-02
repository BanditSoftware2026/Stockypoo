import Foundation
import CoreData

/// Fetches recent prices for holdings whose stored price is stale or missing.
@MainActor
struct StalePriceRefreshService {

    /// Replaced by tests; otherwise the provider is chosen per stock.
    var providerOverride: MarketDataProvider?
    /// Decides which calendar day a moment falls on. Fixed by tests.
    var localCalendar: Calendar = .current
    /// Replaced by tests to simulate a failed save.
    var save: @Sendable (NSManagedObjectContext) throws -> Void = { try $0.save() }

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    /// Holdings that are already current are left alone to save API requests.
    nonisolated static func stockIDsNeedingPrices(
        in valuation: PortfolioMarketValuation
    ) -> Set<UUID> {
        Set(valuation.holdings
            .filter { $0.status == .stalePrice || $0.status == .missingPrice }
            .map(\.stockID))
    }

    /// Fetches and saves a year of closing prices for one catalogue stock.
    func importHistory(
        for stock: Stock,
        using provider: MarketDataProvider,
        asOf endDate: Date = Date(),
        in context: NSManagedObjectContext
    ) async throws {
        let lastDay = UTCDateBoundary.localCalendarDayAsUTC(for: endDate, localCalendar: localCalendar)
        let firstDay = utcCalendar.date(byAdding: .year, value: -1, to: lastDay)!
        let stockID = await context.perform { stock.objectID }
        try await synchroniseAndSave(
            stockID,
            from: firstDay,
            through: lastDay,
            using: provider,
            in: context
        )
    }

    /// As above, with the provider chosen for the stock.
    func importHistory(for stock: Stock, in context: NSManagedObjectContext) async throws {
        let instrumentID = await context.perform { stock.providerInstrumentID }
        let provider = try provider(forInstrumentID: instrumentID)
        try await importHistory(for: stock, using: provider, in: context)
    }

    /// Fetches and saves closing prices from a given day, however long ago,
    /// such as the day a ticker changed.
    func importHistory(
        for stock: Stock,
        from startDate: Date,
        asOf endDate: Date = Date(),
        in context: NSManagedObjectContext
    ) async throws {
        let lastDay = UTCDateBoundary.localCalendarDayAsUTC(for: endDate, localCalendar: localCalendar)
        let (stockID, instrumentID) = await context.perform {
            (stock.objectID, stock.providerInstrumentID)
        }
        try await synchroniseAndSave(
            stockID,
            from: startDate,
            through: lastDay,
            using: try provider(forInstrumentID: instrumentID),
            in: context
        )
    }

    /// Returns one message for each stock that could not be fetched.
    /// A failure does not stop the remaining stocks.
    func refresh(
        _ valuation: PortfolioMarketValuation,
        asOf endDate: Date = Date(),
        in context: NSManagedObjectContext
    ) async -> [String] {
        let stockIDs = Self.stockIDsNeedingPrices(in: valuation)
        guard !stockIDs.isEmpty else { return [] }

        let request: NSFetchRequest<Stock> = Stock.fetchRequest()
        request.predicate = NSPredicate(format: "id IN %@ AND SUBQUERY(listingEvents, $e, $e.typeRawValue == %@).@count == 0",
                                        Array(stockIDs), StockListingEventType.delisting.rawValue)
        request.sortDescriptors = [NSSortDescriptor(key: "symbol", ascending: true)]

        // Read managed object values on the context's queue.
        let stocks: [(stockID: NSManagedObjectID, symbol: String?, instrumentID: String?)]
        do {
            stocks = try await context.perform {
                try context.fetch(request).map {
                    (stockID: $0.objectID, symbol: $0.symbol, instrumentID: $0.providerInstrumentID)
                }
            }
        } catch {
            return [error.localizedDescription]
        }

        let lastDay = UTCDateBoundary.localCalendarDayAsUTC(for: endDate, localCalendar: localCalendar)
        let firstDay = utcCalendar.date(byAdding: .day, value: -30, to: lastDay)!
        var failures: [String] = []

        for (stockID, symbol, instrumentID) in stocks {
            do {
                try await synchroniseAndSave(
                    stockID,
                    from: firstDay,
                    through: lastDay,
                    using: try provider(forInstrumentID: instrumentID),
                    in: context
                )
            } catch {
                failures.append("\(symbol ?? "Unknown"): \(error.localizedDescription)")
            }
        }

        return failures
    }

    /// Imports and saves one stock in its own context, so a failure leaves no
    /// pending changes and never saves or discards the caller's other edits.
    /// The stock must already be saved.
    private func synchroniseAndSave(
        _ stockID: NSManagedObjectID,
        from startDate: Date,
        through endDate: Date,
        using provider: MarketDataProvider,
        in context: NSManagedObjectContext
    ) async throws {
        var root = context
        while let parent = root.parent { root = parent }
        let isolated = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        isolated.persistentStoreCoordinator = root.persistentStoreCoordinator
        isolated.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

        _ = try await MarketDataSyncService().synchronise(
            stockID: stockID,
            from: startDate,
            through: endDate,
            using: provider,
            in: isolated,
            // Coverage can include today while its closing price is still missing.
            refetchingRecent: true
        )

        let save = self.save
        let changes: [AnyHashable: Any] = try await isolated.perform {
            try isolated.obtainPermanentIDs(for: Array(isolated.insertedObjects))
            let changes: [AnyHashable: Any] = [
                NSInsertedObjectIDsKey: isolated.insertedObjects.map(\.objectID),
                NSUpdatedObjectIDsKey: isolated.updatedObjects.map(\.objectID)
            ]
            try save(isolated)
            return changes
        }
        // Show the saved prices straight away.
        NSManagedObjectContext.mergeChanges(fromRemoteContextSave: changes, into: [context])
    }

    /// Matches the provider choice made by the buy and sell screens.
    private func provider(forInstrumentID instrumentID: String?) throws -> MarketDataProvider {
        if let providerOverride { return providerOverride }

        let usesLondonStrategicEdge = Int64(instrumentID ?? "") != nil

        if usesLondonStrategicEdge {
            guard let apiKey = try MarketDataCredentialStore.credential(for: .londonStrategicEdge),
                  !apiKey.isEmpty else {
                throw StalePriceRefreshError.missingCredential("London Strategic Edge")
            }
            return LondonStrategicEdgeProvider(apiKey: apiKey)
        }

        guard let apiKey = try MarketDataCredentialStore.credential(for: .twelveData),
              !apiKey.isEmpty else {
            throw StalePriceRefreshError.missingCredential("Twelve Data")
        }
        return TwelveDataProvider(apiKey: apiKey)
    }
}

enum StalePriceRefreshError: LocalizedError {
    case missingCredential(String)

    var errorDescription: String? {
        switch self {
        case .missingCredential(let provider):
            return "Add a \(provider) API key in Provider Settings."
        }
    }
}

/// Decides whether a stored closing price is too old to trade on.
enum ExpectedClosingDate {
    private static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    /// The last weekday before the trade date, never looking past today.
    /// Market holidays are not known, so they can cause one extra fetch.
    static func latest(before tradeDate: Date, now: Date = Date()) -> Date {
        let selectedDay = UTCDateBoundary.localCalendarDayAsUTC(for: min(tradeDate, now))
        var day = utcCalendar.startOfDay(for: selectedDay)

        repeat {
            day = utcCalendar.date(byAdding: .day, value: -1, to: day)!
        } while utcCalendar.isDateInWeekend(day)

        return day
    }

    static func isOutdated(_ priceDate: Date, forTradeOn tradeDate: Date, now: Date = Date()) -> Bool {
        priceDate < latest(before: tradeDate, now: now)
    }
}
