import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class MarketDataDividendCatalogueSyncServiceTests: XCTestCase {

    func testPaymentProcessingRequiresCompleteCatalogue() {
        XCTAssertTrue(
            MarketDataDividendCataloguePaymentPolicy.shouldProcess(
                processPayments: true,
                pendingCount: 0,
                hasDeferredResults: false
            )
        )
    }

    func testPaymentProcessingIsDeferredWhenStocksArePending() {
        XCTAssertFalse(
            MarketDataDividendCataloguePaymentPolicy.shouldProcess(
                processPayments: true,
                pendingCount: 1,
                hasDeferredResults: false
            )
        )
    }

    func testPaymentProcessingIsDeferredWhenAnyResultIsDeferred() {
        XCTAssertFalse(
            MarketDataDividendCataloguePaymentPolicy.shouldProcess(
                processPayments: true,
                pendingCount: 0,
                hasDeferredResults: true
            )
        )
    }

    func testPaymentProcessingCanBeDisabledForCompleteCatalogue() {
        XCTAssertFalse(
            MarketDataDividendCataloguePaymentPolicy.shouldProcess(
                processPayments: false,
                pendingCount: 0,
                hasDeferredResults: false
            )
        )
    }


    func testSynchronisesActiveStocksInSymbolOrderAndReportsProgress() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        let vod = makeStock(in: context, symbol: "VOD")
        let aapl = makeStock(in: context, symbol: "AAPL")
        let inactive = makeStock(in: context, symbol: "ZZZ")
        inactive.isActive = false

        let provider = CatalogueDividendStubProvider()
        var progress: [(Int, Int, String)] = []

        let summary = try await MarketDataDividendCatalogueSyncService()
            .synchroniseActiveStocks(
                from: utcDate(year: 2026, month: 1, day: 1),
                through: utcDate(year: 2026, month: 12, day: 10),
                using: provider,
                in: context,
                progress: { completed, total, symbol in
                    progress.append((completed, total, symbol))
                }
            )

        XCTAssertEqual(summary.totalCount, 2)
        XCTAssertEqual(summary.succeededCount, 2)
        XCTAssertEqual(summary.failedCount, 0)
        XCTAssertEqual(provider.requestedSymbols, ["AAPL", "VOD"])
        XCTAssertEqual(progress.map { $0.2 }, ["AAPL", "VOD"])
        XCTAssertEqual(progress.map { $0.0 }, [1, 2])
        XCTAssertEqual(progress.map { $0.1 }, [2, 2])
        XCTAssertNotNil(aapl.id)
        XCTAssertNotNil(vod.id)
    }

    func testEmptyCatalogueReturnsEmptySummary() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let provider = CatalogueDividendStubProvider()

        let summary = try await MarketDataDividendCatalogueSyncService()
            .synchroniseActiveStocks(
                from: utcDate(year: 2026, month: 1, day: 1),
                through: utcDate(year: 2026, month: 12, day: 10),
                using: provider,
                in: context
            )

        XCTAssertEqual(summary.totalCount, 0)
        XCTAssertEqual(summary.succeededCount, 0)
        XCTAssertEqual(summary.failedCount, 0)
        XCTAssertTrue(provider.requestedSymbols.isEmpty)
    }

    private func makeStock(
        in context: NSManagedObjectContext,
        symbol: String
    ) -> Stock {
        Stock(
            context: context,
            symbol: symbol,
            companyName: symbol,
            exchangeCode: "LSE",
            countryCode: "GB",
            currencyCode: "GBP"
        )
    }

    private func utcDate(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}

private final class CatalogueDividendStubProvider: MarketDataProvider {
    let identifier = "catalogue-dividend-test-provider"
    var requestedSymbols: [String] = []

    func fetchDailyPrices(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataPricePoint] {
        []
    }

    func fetchDividendEvents(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataDividendEvent] {
        requestedSymbols.append(instrument.symbol)
        return []
    }
}
