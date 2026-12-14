import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class MarketDataCatalogueSyncServiceTests: XCTestCase {

    func testSynchronisesEveryActiveStockInSymbolOrder() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        _ = makeStock("VOD", in: context)
        _ = makeStock("AAPL", in: context)
        let inactive = makeStock("OLD", in: context)
        inactive.isActive = false

        let provider = CatalogueStubProvider()
        var progress: [(Int, Int, String)] = []

        let summary = try await MarketDataCatalogueSyncService()
            .synchroniseActiveStocks(
                from: utcDate(year: 2026, month: 1, day: 1),
                through: utcDate(year: 2026, month: 12, day: 10),
                using: provider,
                in: context
            ) { completed, total, symbol in
                progress.append((completed, total, symbol))
            }

        XCTAssertEqual(summary.totalCount, 2)
        XCTAssertEqual(summary.succeededCount, 2)
        XCTAssertEqual(summary.failedCount, 0)
        XCTAssertEqual(provider.requestedSymbols, ["AAPL", "VOD"])
        XCTAssertEqual(progress.map { $0.2 }, ["AAPL", "VOD"])
        XCTAssertTrue(progress.allSatisfy { $0.1 == 2 })
    }

    func testOneProviderFailureDoesNotPreventOtherStocksSynchronising() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        _ = makeStock("AAPL", in: context)
        _ = makeStock("VOD", in: context)

        let provider = CatalogueStubProvider(failingSymbols: ["AAPL"])

        let summary = try await MarketDataCatalogueSyncService()
            .synchroniseActiveStocks(
                from: utcDate(year: 2026, month: 1, day: 1),
                through: utcDate(year: 2026, month: 12, day: 10),
                using: provider,
                in: context
            )

        XCTAssertEqual(summary.totalCount, 2)
        XCTAssertEqual(summary.succeededCount, 1)
        XCTAssertEqual(summary.failedCount, 1)
        XCTAssertEqual(summary.results.first?.symbol, "AAPL")
        XCTAssertNotNil(summary.results.first?.failureMessage)
        XCTAssertEqual(summary.results.last?.symbol, "VOD")
        XCTAssertTrue(summary.results.last?.succeeded == true)
    }

    func testRateLimitPausesQueueAndRetryOrderUsesLastAttemptedDate() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let aapl = makeStock("AAPL", in: context)
        let msft = makeStock("MSFT", in: context)
        let vod = makeStock("VOD", in: context)

        let provider = CatalogueStubProvider(rateLimitedSymbols: ["MSFT"])
        let start = utcDate(year: 2026, month: 1, day: 1)
        let end = utcDate(year: 2026, month: 12, day: 10)

        let first = try await MarketDataCatalogueSyncService()
            .synchroniseActiveStocks(
                from: start,
                through: end,
                using: provider,
                in: context
            )

        XCTAssertEqual(provider.requestedSymbols, ["AAPL", "MSFT"])
        XCTAssertEqual(first.succeededCount, 1)
        XCTAssertEqual(first.failedCount, 0)
        XCTAssertEqual(first.pendingCount, 2)
        XCTAssertNil(
            try context.marketDataSyncState(
                for: msft,
                providerIdentifier: provider.identifier
            )?.lastAttemptedAt,
            "A rate-limited stock must retain its retry position."
        )

        provider.requestedSymbols.removeAll()
        provider.rateLimitedSymbols = []
        UserDefaults.standard.removeObject(
            forKey: "providerRequestGate.cooldown.\(provider.identifier)"
        )

        let second = try await MarketDataCatalogueSyncService()
            .synchroniseActiveStocks(
                from: start,
                through: end,
                using: provider,
                in: context
            )

        XCTAssertEqual(second.succeededCount, 3)
        XCTAssertEqual(provider.requestedSymbols, ["MSFT", "VOD"])

        let aaplState = try XCTUnwrap(
            context.marketDataSyncState(for: aapl, providerIdentifier: provider.identifier)
        )
        let msftState = try XCTUnwrap(
            context.marketDataSyncState(for: msft, providerIdentifier: provider.identifier)
        )
        let vodState = try XCTUnwrap(
            context.marketDataSyncState(for: vod, providerIdentifier: provider.identifier)
        )

        XCTAssertLessThan(
            try XCTUnwrap(msftState.lastAttemptedAt),
            try XCTUnwrap(vodState.lastAttemptedAt)
        )
        XCTAssertLessThan(
            try XCTUnwrap(vodState.lastAttemptedAt),
            try XCTUnwrap(aaplState.lastAttemptedAt)
        )
    }

    func testEmptyCatalogueReturnsEmptySummary() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let provider = CatalogueStubProvider()

        let summary = try await MarketDataCatalogueSyncService()
            .synchroniseActiveStocks(
                from: utcDate(year: 2026, month: 1, day: 1),
                through: utcDate(year: 2026, month: 12, day: 10),
                using: provider,
                in: context
            )

        XCTAssertEqual(summary.totalCount, 0)
        XCTAssertEqual(summary.succeededCount, 0)
        XCTAssertTrue(provider.requestedSymbols.isEmpty)
    }

    private func makeStock(
        _ symbol: String,
        in context: NSManagedObjectContext
    ) -> Stock {
        Stock(
            context: context,
            symbol: symbol,
            companyName: symbol,
            exchangeCode: "NASDAQ",
            countryCode: "US",
            currencyCode: "USD"
        )
    }

    private func utcDate(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(
            from: DateComponents(year: year, month: month, day: day)
        )!
    }
}

private final class CatalogueStubProvider: MarketDataProvider {
    let identifier = "catalogue-test-provider-\(UUID().uuidString)"
    var requestedSymbols: [String] = []
    let failingSymbols: Set<String>
    var rateLimitedSymbols: Set<String>

    init(
        failingSymbols: Set<String> = [],
        rateLimitedSymbols: Set<String> = []
    ) {
        self.failingSymbols = failingSymbols
        self.rateLimitedSymbols = rateLimitedSymbols
    }

    func fetchDailyPrices(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataPricePoint] {
        requestedSymbols.append(instrument.symbol)

        if rateLimitedSymbols.contains(instrument.symbol) {
            throw MarketDataProviderError.rateLimited(message: "Test rate limit.")
        }
        if failingSymbols.contains(instrument.symbol) {
            throw CatalogueProviderError.expectedFailure
        }

        return []
    }

    func fetchDividendEvents(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataDividendEvent] {
        []
    }
}

private enum CatalogueProviderError: Error {
    case expectedFailure
}
