import XCTest
import CoreData
@testable import Stockypoo

final class StockListingChangeServiceTests: XCTestCase {
    private var controller: PersistenceController!
    private var context: NSManagedObjectContext { controller.container.viewContext }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    private var service: StockListingChangeService {
        StockListingChangeService(localCalendar: calendar)
    }
    private var date: Date {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: 1))!
    }

    override func setUp() {
        super.setUp()
        controller = PersistenceController(inMemory: true)
    }

    func testTickerChangeCanBeUndone() throws {
        let stock = makeStock("OLD")
        stock.providerInstrumentID = "42"

        try service.changeTicker(of: stock, to: " new ", providerInstrumentID: "77",
                                 companyName: "New plc", effectiveDate: date, in: context)
        XCTAssertEqual(stock.symbol, "NEW")
        XCTAssertEqual(stock.providerInstrumentID, "77")
        XCTAssertEqual(stock.companyName, "New plc")
        XCTAssertEqual(stock.latestTickerChangeDate, date)

        let event = try XCTUnwrap(firstEvent())
        try service.remove(event, in: context)
        XCTAssertEqual(stock.symbol, "OLD")
        XCTAssertEqual(stock.providerInstrumentID, "42")
        XCTAssertEqual(stock.companyName, "OLD plc")
        XCTAssertNil(stock.latestTickerChangeDate)
    }

    func testTickerAlreadyInUseIsRefused() throws {
        let stock = makeStock("OLD")
        _ = makeStock("NEW")

        XCTAssertThrowsError(
            try service.changeTicker(of: stock, to: "NEW", providerInstrumentID: "77", effectiveDate: date, in: context)
        ) { XCTAssertEqual($0 as? StockListingChangeError, .symbolInUse) }
        XCTAssertEqual(stock.symbol, "OLD")
    }

    func testDelistingDeactivatesAndCanBeUndone() throws {
        let stock = makeStock("GONE")
        stock.isWatchlisted = true

        try service.delist(stock, effectiveDate: date, in: context)
        XCTAssertFalse(stock.isActive)
        XCTAssertTrue(stock.isDelisted)

        let event = try XCTUnwrap(firstEvent())
        try service.remove(event, in: context)
        XCTAssertTrue(stock.isActive)
        XCTAssertTrue(stock.isWatchlisted)
        XCTAssertFalse(stock.isDelisted)
    }

    func testAnInactiveStockCannotBeDelisted() {
        let stock = makeStock("OLD")
        stock.isActive = false

        XCTAssertThrowsError(try service.delist(stock, effectiveDate: date, in: context)) {
            XCTAssertEqual($0 as? StockListingChangeError, .notActive)
        }
        XCTAssertFalse(stock.isDelisted)
    }

    func testOnlyCompletedTradesBlockADelisting() throws {
        let stock = makeStock("GONE")
        let trade = makeTrade(of: stock, in: makePortfolio(), on: date)

        XCTAssertThrowsError(try service.delist(stock, effectiveDate: date, in: context)) {
            XCTAssertEqual($0 as? StockListingChangeError, .tradesAfterDelisting)
        }
        trade.statusRawValue = TransactionStatus.cancelled.rawValue
        XCTAssertNoThrow(try service.delist(stock, effectiveDate: date, in: context))
    }

    func testADelistedHoldingCanBeSoldButNotBought() throws {
        let stock = makeStock("GONE")
        let holder = makePortfolio()
        _ = try InvestmentPurchaseService(banditFeeRate: .zero).purchase(
            stock: stock, for: holder, quantity: 10, pricePerShare: 100,
            exchangeRateToGBP: Decimal(1) / 100, marketPriceAsOf: day(-10),
            executedAt: day(-10), in: context
        )
        try service.delist(stock, effectiveDate: date, in: context)

        XCTAssertThrowsError(try InvestmentPurchaseService(banditFeeRate: .zero).purchase(
            stock: stock, for: holder, quantity: 1, pricePerShare: 100,
            exchangeRateToGBP: Decimal(1) / 100, marketPriceAsOf: day(1),
            executedAt: day(1), in: context
        )) {
            guard let error = $0 as? InvestmentPurchaseError, case .delisted = error else {
                return XCTFail("Unexpected error: \($0)")
            }
        }
        XCTAssertNoThrow(try InvestmentSaleService(banditFeeRate: .zero).sell(
            stock: stock, from: holder, quantity: 10, pricePerShare: 100,
            exchangeRateToGBP: Decimal(1) / 100, marketPriceAsOf: day(1),
            executedAt: day(1), in: context
        ))
    }

    func testChangesMustBeInOrderAndUndoneLatestFirst() throws {
        let stock = makeStock("OLD")
        try service.changeTicker(of: stock, to: "NEW", providerInstrumentID: "77", effectiveDate: date, in: context)
        let first = try XCTUnwrap(firstEvent())

        XCTAssertThrowsError(
            try service.changeTicker(of: stock, to: "NEXT", providerInstrumentID: "77", effectiveDate: date, in: context)
        ) { XCTAssertEqual($0 as? StockListingChangeError, .beforeEarlierChange) }

        try service.delist(stock, effectiveDate: day(1), in: context)
        XCTAssertThrowsError(try service.remove(first, in: context)) {
            XCTAssertEqual($0 as? StockListingChangeError, .notLatestChange)
        }
    }

    func testImportsLeaveDataBeforeATickerChangeAlone() throws {
        let stock = makeStock("OLD")
        let importer = MarketDataImportService()
        _ = try importer.importDailyPrices(
            [price(100, on: day(-1))], for: stock, sourceIdentifier: "test", in: context
        )
        try service.changeTicker(of: stock, to: "NEW", providerInstrumentID: "77", effectiveDate: date, in: context)

        _ = try importer.importDailyPrices(
            [price(999, on: day(-1)), price(110, on: date)],
            for: stock, sourceIdentifier: "test", in: context
        )
        let request: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "tradingDate", ascending: true)]
        XCTAssertEqual(try context.fetch(request).map { $0.closePrice?.intValue }, [100, 110])
    }

    func testPricesCannotBeImportedAfterADelisting() async throws {
        let stock = makeStock("GONE")
        try service.delist(stock, effectiveDate: date, in: context)

        do {
            // The refusal comes before any request, so the key is never used.
            _ = try await MarketDataSyncService().synchronise(
                stock: stock, from: day(-5), through: date,
                using: LondonStrategicEdgeProvider(apiKey: "unused"), in: context
            )
            XCTFail("Expected the import to be refused")
        } catch {
            guard let syncError = error as? MarketDataSyncError, case .delisted = syncError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testANewTickerMustMatchSymbolAndCurrency() {
        let instruments = [
            LondonStrategicEdgeInstrument(symbol: "NEWER", name: "Other", pairID: 1, isActive: true),
            LondonStrategicEdgeInstrument(symbol: "NEW", name: "New plc", pairID: 2, isActive: true)
        ]

        XCTAssertEqual(
            StockListingChangeService.match(for: "new", currencyCode: "GBX", in: instruments)?.pairID, 2
        )
        XCTAssertNil(
            StockListingChangeService.match(for: "NEW", currencyCode: "USD", in: instruments)
        )
    }

    func testATickerChangeMakesTheNextSyncRequestTheWholeRangeAgain() async throws {
        let stock = makeStock("OLD")
        let provider = RangeRecordingProvider()
        func sync() async throws {
            _ = try await MarketDataSyncService().synchronise(
                stock: stock, from: day(-10), through: day(5), using: provider, in: context
            )
        }
        try await sync()

        try service.changeTicker(of: stock, to: "NEW", providerInstrumentID: "77",
                                 effectiveDate: date, in: context)
        try await sync()

        XCTAssertEqual(provider.requestedStarts, [day(-10), day(-10)])
    }

    func testOnlyAnActiveListingIsMatched() {
        let inactive = LondonStrategicEdgeInstrument(symbol: "NEW", name: "Old line", pairID: 1, isActive: false)
        let active = LondonStrategicEdgeInstrument(symbol: "NEW", name: "New plc", pairID: 2, isActive: true)

        XCTAssertEqual(
            StockListingChangeService.match(for: "NEW", currencyCode: "GBX", in: [inactive, active])?.pairID, 2
        )
        XCTAssertNil(
            StockListingChangeService.match(for: "NEW", currencyCode: "GBX", in: [inactive])
        )
    }

    func testASaleAfterTheDateDoesNotBlockADelisting() {
        let stock = makeStock("GONE")
        let trade = makeTrade(of: stock, in: makePortfolio(), on: day(1))
        trade.tradeTypeRawValue = TradeType.sell.rawValue

        XCTAssertNoThrow(try service.delist(stock, effectiveDate: date, in: context))
    }

    @MainActor
    func testHistoryIsRefreshedFromAChangeOverAYearAgo() async throws {
        let stock = makeStock("OLD")
        let changedOn = day(-500)
        try service.changeTicker(of: stock, to: "NEW", providerInstrumentID: "77",
                                 effectiveDate: changedOn, in: context)
        let provider = RangeRecordingProvider()
        var refresh = StalePriceRefreshService()
        refresh.providerOverride = provider
        refresh.localCalendar = calendar

        try await refresh.importHistory(for: stock, from: changedOn, asOf: date, in: context)

        XCTAssertEqual(provider.requestedStarts, [changedOn])
    }

    func testABackdatedBuyBeforeATickerChangeCanBePriced() async throws {
        let stock = makeStock("OLD")
        _ = try MarketDataImportService().importDailyPrices(
            [price(100, on: day(-20))], for: stock, sourceIdentifier: "test", in: context
        )
        try service.changeTicker(of: stock, to: "NEW", providerInstrumentID: "77",
                                 effectiveDate: date, in: context)

        // The stub returns one price on the first day requested.
        _ = try await MarketDataSyncService().synchronise(
            stock: stock, from: day(-5), through: day(-5),
            using: RangeRecordingProvider(), in: context
        )

        let request: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "tradingDate", ascending: true)]
        let bars = try context.fetch(request)
        XCTAssertEqual(bars.map(\.tradingDate), [day(-20), day(-5)])
        XCTAssertEqual(bars.map { $0.closePrice?.intValue }, [100, 1])
    }

    func testImportsAddMissingEventsBeforeATickerChangeAndKeepStoredOnes() throws {
        let stock = makeStock("OLD")
        let importer = MarketDataImportService()
        func dividend(_ amount: Decimal, _ offset: Int) -> MarketDataDividendEvent {
            MarketDataDividendEvent(exDate: day(offset), amountPerShare: amount, currencyCode: "GBX")
        }
        func split(_ ratio: Decimal, _ offset: Int) -> MarketDataStockSplitEvent {
            MarketDataStockSplitEvent(effectiveDate: day(offset), numerator: ratio, denominator: 1)
        }
        _ = try importer.importDividendEvents(
            [dividend(1, -200)], for: stock, sourceIdentifier: "test", in: context
        )
        _ = try importer.importStockSplitEvents(
            [split(2, -200)], for: stock, sourceIdentifier: "test", in: context
        )
        try service.changeTicker(of: stock, to: "NEW", providerInstrumentID: "77",
                                 effectiveDate: date, in: context)

        _ = try importer.importDividendEvents(
            [dividend(9, -200), dividend(3, -100)], for: stock, sourceIdentifier: "test", in: context
        )
        _ = try importer.importStockSplitEvents(
            [split(9, -200), split(3, -100)], for: stock, sourceIdentifier: "test", in: context
        )

        let dividends = stock.marketDividendEvents as? Set<MarketDividendEvent> ?? []
        XCTAssertEqual(dividends.compactMap { $0.amountPerShare?.intValue }.sorted(), [1, 3])
        let splits = stock.stockSplitEvents as? Set<StockSplitEvent> ?? []
        XCTAssertEqual(splits.compactMap { $0.numerator?.intValue }.sorted(), [2, 3])
    }

    @MainActor
    func testAnUnsupportedMarketHasNoFallbackProvider() async throws {
        let stock = Stock(context: context, symbol: "ABC", companyName: "ABC",
                          exchangeCode: "XETRA", countryCode: "DE", currencyCode: "EUR")
        try context.save()

        do {
            try await StalePriceRefreshService().importHistory(for: stock, from: date, in: context)
            XCTFail("Expected the refresh to be refused")
        } catch {
            guard let refusal = error as? StalePriceRefreshError, case .unsupportedMarket = refusal else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: date)!
    }

    private func price(_ value: Decimal, on date: Date) -> MarketDataPricePoint {
        MarketDataPricePoint(
            tradingDate: date, openPrice: value, highPrice: value, lowPrice: value,
            closePrice: value, adjustedClosePrice: nil, volume: 0, currencyCode: "GBX"
        )
    }

    private func makePortfolio() -> Portfolio {
        let portfolio = Portfolio(context: context, name: "Test")
        portfolio.startDate = day(-30)
        return portfolio
    }

    private func makeTrade(of stock: Stock, in portfolio: Portfolio, on date: Date) -> TradeTransaction {
        TradeTransaction(context: context, portfolio: portfolio, stock: stock, tradeType: .buy,
            quantity: 10, pricePerShare: 100, tradeCurrencyCode: "GBX",
            exchangeRateToGBP: Decimal(1) / 100, banditFeeGBP: 0, executedAt: date)
    }

    private func firstEvent() throws -> StockListingEvent? {
        let request: NSFetchRequest<StockListingEvent> = StockListingEvent.fetchRequest()
        return try context.fetch(request).first
    }

    private func makeStock(_ symbol: String) -> Stock {
        Stock(context: context, symbol: symbol, companyName: "\(symbol) plc",
              exchangeCode: "LSE", countryCode: "GB", currencyCode: "GBX")
    }
}

private final class RangeRecordingProvider: MarketDataProvider {
    let identifier = "listing-change-test-provider"
    var requestedStarts: [Date] = []

    func fetchDailyPrices(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataPricePoint] {
        requestedStarts.append(startDate)
        return [MarketDataPricePoint(
            tradingDate: startDate, openPrice: 1, highPrice: 1, lowPrice: 1,
            closePrice: 1, adjustedClosePrice: nil, volume: 0, currencyCode: "GBX"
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
