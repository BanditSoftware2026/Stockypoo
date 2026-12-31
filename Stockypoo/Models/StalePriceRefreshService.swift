import Foundation
import CoreData

/// Fetches recent prices for holdings whose stored price is stale or missing.
@MainActor
struct StalePriceRefreshService {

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
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let lastDay = UTCDateBoundary.localCalendarDayAsUTC(for: endDate)
        let firstDay = calendar.date(byAdding: .year, value: -1, to: lastDay)!
        _ = try await MarketDataSyncService().synchronise(
            stock: stock,
            from: firstDay,
            through: lastDay,
            using: provider,
            in: context,
            refetchingRecent: true
        )
        try await context.perform { try context.save() }
    }

    /// As above, with the provider chosen for the stock.
    func importHistory(for stock: Stock, in context: NSManagedObjectContext) async throws {
        try await importHistory(for: stock, using: try provider(for: stock), in: context)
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
        request.predicate = NSPredicate(format: "id IN %@", Array(stockIDs))
        request.sortDescriptors = [NSSortDescriptor(key: "symbol", ascending: true)]

        let stocks: [Stock]
        do {
            stocks = try context.fetch(request)
        } catch {
            return [error.localizedDescription]
        }

        let startDate = Calendar.current.date(byAdding: .day, value: -30, to: endDate) ?? endDate
        var failures: [String] = []

        for stock in stocks {
            do {
                _ = try await MarketDataSyncService().synchronise(
                    stock: stock,
                    from: startDate,
                    through: endDate,
                    using: try provider(for: stock),
                    in: context
                )
            } catch {
                failures.append("\(stock.symbol ?? "Unknown"): \(error.localizedDescription)")
            }
        }

        return failures
    }

    /// Matches the provider choice made by the buy and sell screens.
    private func provider(for stock: Stock) throws -> MarketDataProvider {
        let usesLondonStrategicEdge = Int64(stock.providerInstrumentID ?? "") != nil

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
