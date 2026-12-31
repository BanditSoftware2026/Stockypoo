import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class StalePriceRefreshServiceTests: XCTestCase {

    func testOnlyStaleAndMissingPricesAreRequested() {
        let stale = holding(.stalePrice)
        let missing = holding(.missingPrice)
        let valuation = PortfolioMarketValuation(
            portfolioID: UUID(),
            valuationDate: Date(),
            holdings: [stale, missing, holding(.valued), holding(.missingExchangeRate)],
            skippedHoldingCount: 0
        )

        XCTAssertEqual(
            StalePriceRefreshService.stockIDsNeedingPrices(in: valuation),
            [stale.stockID, missing.stockID]
        )
    }

    func testExpectedClosingDateSkipsWeekendsAndFutureTradeDates() {
        let monday = date(21)

        XCTAssertEqual(ExpectedClosingDate.latest(before: monday, now: monday), date(18))
        XCTAssertEqual(ExpectedClosingDate.latest(before: date(31), now: date(24)), date(23))
        XCTAssertTrue(ExpectedClosingDate.isOutdated(date(17), forTradeOn: monday, now: monday))
        XCTAssertFalse(ExpectedClosingDate.isOutdated(date(18), forTradeOn: monday, now: monday))
    }

    func testAxisLabelsUseCompactUnits() {
        XCTAssertEqual(CompactCurrencyAxisFormatter.string(from: 750), "£750")
        XCTAssertEqual(CompactCurrencyAxisFormatter.string(from: 2_500), "£2.5k")
        XCTAssertEqual(CompactCurrencyAxisFormatter.string(from: 12_500_000), "£12.5m")
        XCTAssertEqual(CompactCurrencyAxisFormatter.string(from: -1_000_000), "-£1m")
    }

    @MainActor
    func testImportingHistorySavesAYearOfPrices() async throws {
        let context = PersistenceController(inMemory: true).container.viewContext
        let stock = Stock(
            context: context,
            symbol: "TEST",
            companyName: "Test Inc",
            exchangeCode: "LSE",
            countryCode: "GB",
            currencyCode: "GBX",
            providerInstrumentID: "1",
            assetType: AssetType.etf,
            isWatchlisted: false,
            marketCode: LondonStrategicEdgeMarket.ukStocks.rawValue
        )
        try context.save()
        let provider = HistoryStubProvider(tradingDate: date(18))

        let localAfternoon = try XCTUnwrap(Calendar.current.date(
            from: DateComponents(year: 2026, month: 12, day: 21, hour: 15)
        ))

        try await StalePriceRefreshService().importHistory(
            for: stock, using: provider, asOf: localAfternoon, in: context
        )

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(
            provider.requestedStart,
            utc.date(from: DateComponents(year: 2025, month: 12, day: 21))
        )
        XCTAssertEqual(provider.requestedEnd, date(21))
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try context.count(for: DailyPriceBar.fetchRequest()), 1)

        // A same-day refresh asks for the last week again, without duplicates.
        try await StalePriceRefreshService().importHistory(
            for: stock, using: provider, asOf: localAfternoon, in: context
        )

        XCTAssertEqual(provider.requestedStart, date(14))
        XCTAssertEqual(provider.requestedEnd, date(21))
        XCTAssertEqual(try context.count(for: DailyPriceBar.fetchRequest()), 1)
    }

    /// A day in December 2026, at midnight UTC.
    private func date(_ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day))!
    }

    private func holding(_ status: PortfolioMarketValuationStatus) -> HoldingMarketValuation {
        HoldingMarketValuation(
            holdingID: UUID(),
            stockID: UUID(),
            symbol: "TEST",
            companyName: "Test Inc",
            quantity: 1,
            costBasisGBP: 1,
            priceDate: nil,
            priceCurrencyCode: nil,
            pricePerShare: nil,
            exchangeRateToGBP: nil,
            marketValueGBP: nil,
            unrealisedGainLossGBP: nil,
            status: status,
            message: nil
        )
    }
}

final class InvestmentHistoryEndingTests: XCTestCase {

    func testSeriesEndsOnTodaysValuationWithoutDuplicatingToday() {
        let yesterday = point(day: 1, value: 10)
        let storedToday = point(day: 2, value: 11)
        let valuation = point(day: 2, value: 12)

        let result = InvestmentHistoryPoint.ending([yesterday, storedToday], with: valuation)

        XCTAssertEqual(result.map(\.marketValueGBP), [10, 12])
        XCTAssertTrue(InvestmentHistoryPoint.ending([], with: valuation).isEmpty)
    }

    private func point(day: Int, value: Decimal) -> InvestmentHistoryPoint {
        InvestmentHistoryPoint(
            date: Date(timeIntervalSince1970: TimeInterval(day * 86_400)),
            marketValueGBP: value,
            investedCapitalGBP: 1
        )
    }
}


private final class HistoryStubProvider: MarketDataProvider {
    let identifier = "history-stub"
    let tradingDate: Date
    private(set) var requestedStart: Date?
    private(set) var requestedEnd: Date?

    init(tradingDate: Date) {
        self.tradingDate = tradingDate
    }

    func fetchDailyPrices(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataPricePoint] {
        requestedStart = startDate
        requestedEnd = endDate
        return [MarketDataPricePoint(
            tradingDate: tradingDate,
            openPrice: 1,
            highPrice: 1,
            lowPrice: 1,
            closePrice: 1,
            adjustedClosePrice: nil,
            volume: 0,
            currencyCode: instrument.currencyCode
        )]
    }

    func fetchDividendEvents(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataDividendEvent] {
        []
    }
}
