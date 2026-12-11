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
    let identifier = "catalogue-test-provider"
    var requestedSymbols: [String] = []
    let failingSymbols: Set<String>

    init(failingSymbols: Set<String> = []) {
        self.failingSymbols = failingSymbols
    }

    func fetchDailyPrices(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataPricePoint] {
        requestedSymbols.append(instrument.symbol)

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
