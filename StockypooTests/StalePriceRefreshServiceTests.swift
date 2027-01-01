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

    func testMarketsTradingEveryDayExpectWeekendPrices() {
        let monday = date(21)

        XCTAssertEqual(
            ExpectedClosingDate.latest(before: monday, tradesEveryDay: true, now: monday),
            date(20)
        )
        XCTAssertTrue(ExpectedClosingDate.isOutdated(
            date(18), forTradeOn: monday, tradesEveryDay: true, now: monday
        ))
    }

    @MainActor
    func testStockWithoutALondonStrategicEdgeMarketIsNotFetched() async throws {
        let context = PersistenceController(inMemory: true).container.viewContext
        let stock = makeStock(in: context)
        stock.marketCode = nil
        stock.exchangeCode = "UNKNOWN"
        try context.save()

        do {
            try await StalePriceRefreshService().importHistory(for: stock, in: context)
            XCTFail("Expected an unsupported market error")
        } catch {
            XCTAssertEqual(error as? StalePriceRefreshError, .unsupportedMarket)
        }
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
        let stock = makeStock(in: context)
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

        let barRequest: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        let firstBar = try XCTUnwrap(context.fetch(barRequest).first)
        let firstFetchedAt = try XCTUnwrap(firstBar.fetchedAt)
        provider.closePrice = 2

        // A same-day refresh asks for the last week again and applies corrections.
        try await StalePriceRefreshService().importHistory(
            for: stock, using: provider, asOf: localAfternoon, in: context
        )

        XCTAssertEqual(provider.requestedStart, date(14))
        XCTAssertEqual(provider.requestedEnd, date(21))
        XCTAssertEqual(try context.count(for: DailyPriceBar.fetchRequest()), 1)
        XCTAssertEqual(firstBar.closePrice?.decimalValue, 2)
        XCTAssertGreaterThan(try XCTUnwrap(firstBar.fetchedAt), firstFetchedAt)
    }

    @MainActor
    func testProviderFailureSavesNoPricesOrCoverage() async throws {
        let context = PersistenceController(inMemory: true).container.viewContext
        let stock = makeStock(in: context)
        try context.save()
        let provider = HistoryStubProvider(tradingDate: date(18))
        provider.error = URLError(.notConnectedToInternet)

        do {
            try await StalePriceRefreshService().importHistory(
                for: stock, using: provider, asOf: date(21), in: context
            )
            XCTFail("Expected the provider error")
        } catch {
            XCTAssertTrue(error is URLError)
        }

        XCTAssertEqual(try context.count(for: DailyPriceBar.fetchRequest()), 0)
        XCTAssertEqual(try context.count(for: MarketDataSyncState.fetchRequest()), 0)
    }

    @MainActor
    func testFailedSaveLeavesNothingPending() async throws {
        let context = PersistenceController(inMemory: true).container.viewContext
        let stock = makeStock(in: context)
        try context.save()
        var service = StalePriceRefreshService()
        service.save = { _ in
            throw NSError(domain: NSCocoaErrorDomain, code: NSPersistentStoreSaveError)
        }

        do {
            try await service.importHistory(
                for: stock, using: HistoryStubProvider(tradingDate: date(18)),
                asOf: date(21), in: context
            )
            XCTFail("Expected the save error")
        } catch {
            XCTAssertEqual((error as NSError).code, NSPersistentStoreSaveError)
        }

        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try context.count(for: DailyPriceBar.fetchRequest()), 0)
        XCTAssertEqual(try context.count(for: MarketDataSyncState.fetchRequest()), 0)
    }

    @MainActor
    func testStaleRefreshSavesPricesButNotOtherPendingEdits() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        try context.save()
        stock.companyName = "Unsaved edit"
        var service = StalePriceRefreshService()
        service.providerOverride = HistoryStubProvider(tradingDate: date(18))
        let valuation = PortfolioMarketValuation(
            portfolioID: UUID(),
            valuationDate: date(21),
            holdings: [holding(.stalePrice, stockID: try XCTUnwrap(stock.id))],
            skippedHoldingCount: 0
        )

        let failures = await service.refresh(valuation, asOf: date(21), in: context)

        XCTAssertEqual(failures, [])
        XCTAssertTrue(context.hasChanges)
        // A separate context only sees what reached the store.
        let reader = persistence.container.newBackgroundContext()
        try await reader.perform {
            XCTAssertEqual(try reader.count(for: DailyPriceBar.fetchRequest()), 1)
            let request: NSFetchRequest<Stock> = Stock.fetchRequest()
            XCTAssertEqual(try reader.fetch(request).first?.companyName, "Test Inc")
        }
    }

    @MainActor
    func testStaleRefreshRefetchesAnAlreadyCoveredPeriod() async throws {
        let context = PersistenceController(inMemory: true).container.viewContext
        let stock = makeStock(in: context)
        try context.save()
        let provider = HistoryStubProvider(tradingDate: date(18))
        let asOf = try XCTUnwrap(Calendar.current.date(
            from: DateComponents(year: 2026, month: 12, day: 21, hour: 0, minute: 30)
        ))
        var service = StalePriceRefreshService()
        service.providerOverride = provider
        try await service.importHistory(
            for: stock, using: provider, asOf: asOf, in: context
        )
        provider.closePrice = 2
        let valuation = PortfolioMarketValuation(
            portfolioID: UUID(),
            valuationDate: date(21),
            holdings: [holding(.stalePrice, stockID: try XCTUnwrap(stock.id))],
            skippedHoldingCount: 0
        )

        let failures = await service.refresh(valuation, asOf: asOf, in: context)

        XCTAssertEqual(failures, [])
        XCTAssertEqual(provider.requestedStart, date(14))
        XCTAssertEqual(provider.requestedEnd, date(21))
        let request: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        let bars = try context.fetch(request)
        XCTAssertEqual(bars.count, 1)
        XCTAssertEqual(bars.first?.closePrice?.decimalValue, 2)
    }

    @MainActor
    func testStaleRefreshRequestsWholeUTCDays() async throws {
        let context = PersistenceController(inMemory: true).container.viewContext
        let stock = makeStock(in: context)
        try context.save()
        let provider = HistoryStubProvider(tradingDate: date(18))
        var service = StalePriceRefreshService()
        service.providerOverride = provider
        let asOf = try XCTUnwrap(Calendar.current.date(
            from: DateComponents(year: 2026, month: 12, day: 21, hour: 15)
        ))
        let valuation = PortfolioMarketValuation(
            portfolioID: UUID(),
            valuationDate: asOf,
            holdings: [holding(.stalePrice, stockID: try XCTUnwrap(stock.id))],
            skippedHoldingCount: 0
        )

        let failures = await service.refresh(valuation, asOf: asOf, in: context)

        XCTAssertEqual(failures, [])
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(
            provider.requestedStart,
            utc.date(from: DateComponents(year: 2026, month: 11, day: 21))
        )
        XCTAssertEqual(provider.requestedEnd, date(21))
    }

    @MainActor
    func testLocalDayAheadOfUTCSetsTheRequestedDates() async throws {
        let context = PersistenceController(inMemory: true).container.viewContext
        let stock = makeStock(in: context)
        try context.save()
        var london = Calendar(identifier: .gregorian)
        london.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        func utcDay(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
            try XCTUnwrap(utc.date(from: DateComponents(year: year, month: month, day: day)))
        }
        // 00:30 on 15 July in London is still 14 July in UTC.
        let asOf = try XCTUnwrap(london.date(
            from: DateComponents(year: 2026, month: 7, day: 15, hour: 0, minute: 30)
        ))
        XCTAssertEqual(utc.component(.day, from: asOf), 14)
        let provider = HistoryStubProvider(tradingDate: try utcDay(2026, 7, 10))
        var service = StalePriceRefreshService()
        service.localCalendar = london
        service.providerOverride = provider
        let valuation = PortfolioMarketValuation(
            portfolioID: UUID(),
            valuationDate: asOf,
            holdings: [holding(.stalePrice, stockID: try XCTUnwrap(stock.id))],
            skippedHoldingCount: 0
        )

        let failures = await service.refresh(valuation, asOf: asOf, in: context)

        XCTAssertEqual(failures, [])
        XCTAssertEqual(provider.requestedStart, try utcDay(2026, 6, 15))
        XCTAssertEqual(provider.requestedEnd, try utcDay(2026, 7, 15))

        // A fresh store has no coverage, so the history import asks for the whole year.
        let freshContext = PersistenceController(inMemory: true).container.viewContext
        let freshStock = makeStock(in: freshContext)
        try freshContext.save()
        try await service.importHistory(
            for: freshStock, using: provider, asOf: asOf, in: freshContext
        )

        XCTAssertEqual(provider.requestedStart, try utcDay(2025, 7, 15))
        XCTAssertEqual(provider.requestedEnd, try utcDay(2026, 7, 15))
    }

    /// Characterisation test, as below for concurrency debugging.
    @MainActor
    func testStaleRefreshWithAPrivateContext() async throws {
        let context = PersistenceController(inMemory: true).container.newBackgroundContext()
        let stockID = try await context.perform {
            let stock = self.makeStock(in: context)
            try context.save()
            return try XCTUnwrap(stock.id)
        }
        var service = StalePriceRefreshService()
        service.providerOverride = HistoryStubProvider(tradingDate: date(18))
        let valuation = PortfolioMarketValuation(
            portfolioID: UUID(),
            valuationDate: date(21),
            holdings: [holding(.stalePrice, stockID: stockID)],
            skippedHoldingCount: 0
        )

        let failures = await service.refresh(valuation, asOf: date(21), in: context)

        XCTAssertEqual(failures, [])
        try await context.perform {
            XCTAssertEqual(try context.count(for: DailyPriceBar.fetchRequest()), 1)
        }
    }

    /// Characterisation test: it only detects off-queue access when run with
    /// the -com.apple.CoreData.ConcurrencyDebug 1 launch argument.
    @MainActor
    func testImportingHistoryIntoAPrivateContext() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.newBackgroundContext()
        let stock = try await context.perform {
            let stock = self.makeStock(in: context)
            try context.save()
            return stock
        }

        try await StalePriceRefreshService().importHistory(
            for: stock, using: HistoryStubProvider(tradingDate: date(18)),
            asOf: date(21), in: context
        )

        try await context.perform {
            XCTAssertFalse(context.hasChanges)
            XCTAssertEqual(try context.count(for: DailyPriceBar.fetchRequest()), 1)
        }
    }

    private func makeStock(in context: NSManagedObjectContext) -> Stock {
        Stock(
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
    }

    /// A day in December 2026, at midnight UTC.
    private func date(_ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day))!
    }

    private func holding(
        _ status: PortfolioMarketValuationStatus,
        stockID: UUID = UUID()
    ) -> HoldingMarketValuation {
        HoldingMarketValuation(
            holdingID: UUID(),
            stockID: stockID,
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
    var closePrice: Decimal = 1
    var error: Error?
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
        if let error { throw error }
        return [MarketDataPricePoint(
            tradingDate: tradingDate,
            openPrice: 1,
            highPrice: 2,
            lowPrice: 1,
            closePrice: closePrice,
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
