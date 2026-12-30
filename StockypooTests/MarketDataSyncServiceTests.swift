import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class MarketDataSyncServiceTests: XCTestCase {

    func testFirstSyncDownloadsRequestedHistoryAndStoresCoverage() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let provider = StubMarketDataProvider(points: [
            pricePoint(on: utcDate(year: 2026, month: 12, day: 8)),
            pricePoint(on: utcDate(year: 2026, month: 12, day: 9))
        ])
        let start = utcDate(year: 2026, month: 1, day: 1)
        let end = utcDate(year: 2026, month: 12, day: 10)

        let result = try await MarketDataSyncService().synchronise(
            stock: stock,
            from: start,
            through: end,
            using: provider,
            in: context
        )

        XCTAssertEqual(provider.requestedRanges.count, 1)
        XCTAssertEqual(provider.requestedRanges[0].start, start)
        XCTAssertEqual(provider.requestedRanges[0].end, end)
        XCTAssertEqual(result.imported.insertedCount, 2)

        let stateRequest: NSFetchRequest<MarketDataSyncState> = MarketDataSyncState.fetchRequest()
        let states = try context.fetch(stateRequest)
        XCTAssertEqual(states.count, 1)
        XCTAssertEqual(states.first?.coveredFromDate, start)
        XCTAssertEqual(states.first?.coveredThroughDate, end)
    }

    func testNextSyncFetchesOnlyNewPeriodWithCorrectionOverlap() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let provider = StubMarketDataProvider(points: [])
        let service = MarketDataSyncService(correctionLookbackDays: 7)
        let start = utcDate(year: 2026, month: 1, day: 1)
        let firstEnd = utcDate(year: 2026, month: 12, day: 1)
        let nextEnd = utcDate(year: 2026, month: 12, day: 10)

        _ = try await service.synchronise(
            stock: stock,
            from: start,
            through: firstEnd,
            using: provider,
            in: context
        )
        provider.requestedRanges.removeAll()

        _ = try await service.synchronise(
            stock: stock,
            from: start,
            through: nextEnd,
            using: provider,
            in: context
        )

        XCTAssertEqual(provider.requestedRanges.count, 1)
        XCTAssertEqual(
            provider.requestedRanges[0].start,
            utcDate(year: 2026, month: 11, day: 24)
        )
        XCTAssertEqual(provider.requestedRanges[0].end, nextEnd)
    }

    func testRequestForAlreadyCoveredHistoricalRangeDoesNotDownloadAgain() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let provider = StubMarketDataProvider(points: [])
        let service = MarketDataSyncService()
        let start = utcDate(year: 2026, month: 1, day: 1)
        let end = utcDate(year: 2026, month: 12, day: 1)

        _ = try await service.synchronise(
            stock: stock,
            from: start,
            through: end,
            using: provider,
            in: context
        )
        provider.requestedRanges.removeAll()

        let result = try await service.synchronise(
            stock: stock,
            from: utcDate(year: 2026, month: 3, day: 1),
            through: utcDate(year: 2026, month: 9, day: 1),
            using: provider,
            in: context
        )

        XCTAssertTrue(provider.requestedRanges.isEmpty)
        XCTAssertEqual(result.requestedRangeCount, 0)
    }


    func testEarlierStartExtendsHistoricalCoverageBackwards() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        try context.obtainPermanentIDs(for: [stock])
        let provider = StubMarketDataProvider(points: [])
        let service = MarketDataSyncService()
        let originalStart = utcDate(year: 2026, month: 1, day: 1)
        let end = utcDate(year: 2026, month: 12, day: 1)
        let earlierStart = utcDate(year: 2025, month: 12, day: 1)

        _ = try await service.synchronise(
            stock: stock,
            from: originalStart,
            through: end,
            using: provider,
            in: context
        )
        provider.requestedRanges.removeAll()

        _ = try await service.synchronise(
            stock: stock,
            from: earlierStart,
            through: end,
            using: provider,
            in: context
        )

        XCTAssertEqual(provider.requestedRanges.count, 1)
        XCTAssertEqual(provider.requestedRanges[0].start, earlierStart)
        XCTAssertEqual(provider.requestedRanges[0].end, originalStart)
    }


    func testLaterDisjointRangeFetchesInterveningCoverageGap() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let provider = StubMarketDataProvider(points: [])
        let service = MarketDataSyncService()
        let originalStart = utcDate(year: 2026, month: 1, day: 1)
        let originalEnd = utcDate(year: 2026, month: 12, day: 1)
        let laterStart = utcDate(year: 2026, month: 12, day: 20)
        let laterEnd = utcDate(year: 2027, month: 1, day: 15)

        _ = try await service.synchronise(
            stock: stock,
            from: originalStart,
            through: originalEnd,
            using: provider,
            in: context
        )
        provider.requestedRanges.removeAll()

        _ = try await service.synchronise(
            stock: stock,
            from: laterStart,
            through: laterEnd,
            using: provider,
            in: context
        )

        XCTAssertEqual(provider.requestedRanges.count, 1)
        XCTAssertEqual(
            provider.requestedRanges[0].start,
            utcDate(year: 2026, month: 11, day: 24)
        )
        XCTAssertEqual(provider.requestedRanges[0].end, laterEnd)
    }

    func testProviderRequestGatePersistsRateLimitCooldown() async throws {
        let suiteName = "ProviderRequestGateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let gate = ProviderRequestGate(minimumInterval: 0, defaults: defaults)
        let retryDate = Date().addingTimeInterval(120)

        try await gate.waitTurn(for: "test-provider")
        await gate.record(
            .rateLimited(message: "Rate limited.", retryAfter: retryDate),
            for: "test-provider"
        )

        do {
            try await gate.waitTurn(for: "test-provider")
            XCTFail("A request should be rejected while the provider cooldown is active.")
        } catch let error as MarketDataProviderError {
            guard case .rateLimited(_, let actualRetryDate) = error else {
                return XCTFail("Expected a rate-limit error.")
            }
            XCTAssertEqual(actualRetryDate, retryDate)
        }
    }

    func testProviderRequestGatePreservesDailyLimitReasonAndCanClearCooldown() async throws {
        let suiteName = "ProviderRequestGateDailyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let gate = ProviderRequestGate(minimumInterval: 0, defaults: defaults)
        let resetDate = Date().addingTimeInterval(3_600)

        await gate.record(
            .dailyRequestLimitReached(message: "Daily allowance exhausted."),
            for: "test-provider",
            dailyQuotaResetDate: resetDate
        )
        await gate.record(
            .rateLimited(message: "Short throttle.", retryAfter: Date().addingTimeInterval(60)),
            for: "test-provider"
        )

        do {
            try await gate.waitTurn(for: "test-provider")
            XCTFail("The active daily quota cooldown should reject the request.")
        } catch let error as MarketDataProviderError {
            guard case .dailyRequestLimitReached(let message) = error else {
                return XCTFail("Expected the daily quota error to remain distinguishable.")
            }
            XCTAssertTrue(message.hasPrefix("Daily allowance exhausted."))
        }

        await gate.clearCooldown(for: "test-provider")
        try await gate.waitTurn(for: "test-provider")
    }

    func testProviderRequestGateClampsUnboundedAndExpiredRetryDates() async throws {
        let suiteName = "ProviderRequestGateBoundsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let gate = ProviderRequestGate(minimumInterval: 0, defaults: defaults)
        let now = Date()

        await gate.record(
            .rateLimited(
                message: "Unbounded.",
                retryAfter: Date().addingTimeInterval(10 * 24 * 60 * 60)
            ),
            for: "long-provider"
        )
        do {
            try await gate.waitTurn(for: "long-provider")
            XCTFail("The long cooldown should remain active.")
        } catch let error as MarketDataProviderError {
            guard case .rateLimited(_, let retryAfter) = error,
                  let retryAfter else {
                return XCTFail("Expected a bounded rate-limit error.")
            }
            XCTAssertLessThanOrEqual(retryAfter.timeIntervalSince(now), 24 * 60 * 60 + 2)
        }

        await gate.record(
            .rateLimited(message: "Expired.", retryAfter: now.addingTimeInterval(-60)),
            for: "expired-provider"
        )
        do {
            try await gate.waitTurn(for: "expired-provider")
            XCTFail("An expired Retry-After must receive the minimum cooldown.")
        } catch let error as MarketDataProviderError {
            guard case .rateLimited(_, let retryAfter) = error,
                  let retryAfter else {
                return XCTFail("Expected the minimum rate-limit cooldown.")
            }
            XCTAssertGreaterThanOrEqual(retryAfter.timeIntervalSince(now), 4)
        }
    }

    private func makeStock(in context: NSManagedObjectContext) -> Stock {
        Stock(
            context: context,
            symbol: "VOD",
            companyName: "Vodafone Group",
            exchangeCode: "LSE",
            countryCode: "GB",
            currencyCode: "GBP"
        )
    }

    private func pricePoint(on date: Date) -> MarketDataPricePoint {
        MarketDataPricePoint(
            tradingDate: date,
            openPrice: 70,
            highPrice: 72,
            lowPrice: 69,
            closePrice: 71,
            adjustedClosePrice: nil,
            volume: 1000,
            currencyCode: "GBP"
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

private final class StubMarketDataProvider: MarketDataProvider {
    let identifier = "sync-test-provider"
    let points: [MarketDataPricePoint]
    var requestedRanges: [(start: Date, end: Date)] = []

    init(points: [MarketDataPricePoint]) {
        self.points = points
    }

    func fetchDailyPrices(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataPricePoint] {
        requestedRanges.append((startDate, endDate))
        return points.filter {
            $0.tradingDate >= startDate && $0.tradingDate <= endDate
        }
    }

    func fetchDividendEvents(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataDividendEvent] {
        []
    }
}



@MainActor
final class MarketIndexSyncServiceTests: XCTestCase {

    private struct StubIndexProvider: MarketIndexDataProvider {
        let identifier = "stub"
        let pointsBySymbol: [String: [MarketIndexPricePoint]]

        func fetchDailyIndexPrices(
            symbol: String,
            currencyCode: String,
            market: MarketIndexProviderMarket,
            from startDate: Date,
            through endDate: Date
        ) async throws -> [MarketIndexPricePoint] {
            guard let points = pointsBySymbol[symbol] else {
                throw LondonStrategicEdgeError.noPriceData
            }
            return points
        }
    }

    private final class RecordingIndexProvider: MarketIndexDataProvider {
        let identifier = "recording"
        private(set) var markets: [String: MarketIndexProviderMarket] = [:]

        func fetchDailyIndexPrices(
            symbol: String,
            currencyCode: String,
            market: MarketIndexProviderMarket,
            from startDate: Date,
            through endDate: Date
        ) async throws -> [MarketIndexPricePoint] {
            markets[symbol] = market
            return []
        }
    }

    private func makeIndex(
        _ name: String,
        symbol: String,
        currency: String,
        market: String = "Test",
        in context: NSManagedObjectContext
    ) -> MarketIndex {
        MarketIndex(
            context: context,
            name: name,
            symbol: symbol,
            market: market,
            countryCode: "GB",
            currencyCode: currency,
            providerSymbol: symbol
        )
    }

    private func points(currency: String) -> [MarketIndexPricePoint] {
        [
            MarketIndexPricePoint(
                tradingDate: Date(timeIntervalSince1970: 86_400),
                indexValue: 100,
                currencyCode: currency
            ),
            MarketIndexPricePoint(
                tradingDate: Date(timeIntervalSince1970: 2 * 86_400),
                indexValue: 101,
                currencyCode: currency
            )
        ]
    }

    private func barCount(in context: NSManagedObjectContext) throws -> Int {
        try context.count(for: IndexPriceBar.fetchRequest() as NSFetchRequest<IndexPriceBar>)
    }

    func testSeederIncludesLSECommodityBasketAndSupportedCommodityQuotes() throws {
        let context = PersistenceController(inMemory: true).container.viewContext

        try MarketIndexCatalogueSeeder.seedIfNeeded(in: context)

        let request: NSFetchRequest<MarketIndex> = MarketIndex.fetchRequest()
        request.predicate = NSPredicate(
            format: "symbol IN %@",
            ["DJCI", "XAU", "XAG", "XCU", "BCO", "WTICO", "NATGAS", "CORN", "SOYBN", "WHEAT", "XPT", "XPD"]
        )
        let indices = try context.fetch(request)
        var bySymbol: [String: MarketIndex] = [:]
        for index in indices {
            guard let symbol = index.symbol else { continue }
            bySymbol[symbol] = index
        }

        XCTAssertEqual(bySymbol.count, 12)
        XCTAssertEqual(bySymbol["DJCI"]?.providerSymbol, "DJCI")
        XCTAssertEqual(bySymbol["DJCI"]?.market, "Commodities · Broad")
        XCTAssertEqual(bySymbol["XAU"]?.providerSymbol, "XAU/USD")
        XCTAssertEqual(bySymbol["XAU"]?.market, "Commodities · Metals")
        XCTAssertEqual(bySymbol["BCO"]?.providerSymbol, "BCO/USD")
        XCTAssertEqual(bySymbol["WHEAT"]?.providerSymbol, "WHEAT/USD")
    }

    func testSyncRoutesEachCategoryToItsProviderMarket() async throws {
        let context = PersistenceController(inMemory: true).container.viewContext
        let gold = makeIndex("Gold", symbol: "XAU/USD", currency: "USD", market: "Commodities · Metals", in: context)
        let ftse = makeIndex("FTSE", symbol: "UKX", currency: "GBP", market: "London", in: context)
        let broad = makeIndex("DJCI", symbol: "DJCI", currency: "USD", market: "Commodities · Broad", in: context)
        try context.save()
        let provider = RecordingIndexProvider()

        _ = try await MarketIndexSyncService().synchronise(
            indices: [gold, ftse, broad],
            from: Date(timeIntervalSince1970: 0),
            through: Date(timeIntervalSince1970: 10 * 86_400),
            using: provider,
            in: context
        )

        XCTAssertEqual(provider.markets, ["XAU/USD": .commodities, "UKX": .indices, "DJCI": .indices])
    }

    func testSeederMovesExistingRowsToTheirCurrentCategory() throws {
        let context = PersistenceController(inMemory: true).container.viewContext
        let dax = makeIndex("DAX", symbol: "DAX", currency: "EUR", market: "Germany", in: context)
        try context.save()

        try MarketIndexCatalogueSeeder.seedIfNeeded(in: context)

        XCTAssertEqual(dax.market, "Europe")
    }

    func testSectionsListIndicesBeforeCommoditiesAndMergeLegacyHeadings() {
        let rows = [
            (name: "Silver", market: "Commodities · Precious Metals"),
            (name: "Wheat", market: "Commodities · Agriculture"),
            (name: "Gold", market: "Commodities · Metals"),
            (name: "DAX", market: "Germany"),
            (name: "FTSE 100", market: "London")
        ]

        let sections = MarketIndexSectionBuilder.sections(
            for: rows,
            market: { $0.market },
            name: { $0.name }
        )

        XCTAssertEqual(sections.map(\.title), [
            "Europe Indices", "London Indices",
            "Commodities — Agriculture", "Commodities — Metals"
        ])
        XCTAssertEqual(sections.last?.items.map(\.name), ["Gold", "Silver"])
    }

    func testFailingIndexDoesNotStopLaterIndices() async throws {
        let context = PersistenceController(inMemory: true).container.viewContext
        let failing = makeIndex("Alpha", symbol: "AAA", currency: "GBP", in: context)
        let working = makeIndex("Beta", symbol: "BBB", currency: "GBP", in: context)
        try context.save()

        let result = try await MarketIndexSyncService().synchronise(
            indices: [failing, working],
            from: Date(timeIntervalSince1970: 0),
            through: Date(timeIntervalSince1970: 10 * 86_400),
            using: StubIndexProvider(pointsBySymbol: ["BBB": points(currency: "GBP")]),
            in: context
        )

        XCTAssertEqual(result.importedCount, 2)
        XCTAssertEqual(result.failures.map(\.indexName), ["Alpha"])
        XCTAssertEqual(try barCount(in: context), 2)
        XCTAssertNotNil(result.failureSummary)
    }

    func testCurrencyMismatchIsReportedAndImportsNothingForThatIndex() async throws {
        let context = PersistenceController(inMemory: true).container.viewContext
        let mismatched = makeIndex("Gamma", symbol: "GGG", currency: "USD", in: context)
        try context.save()

        let result = try await MarketIndexSyncService().synchronise(
            indices: [mismatched],
            from: Date(timeIntervalSince1970: 0),
            through: Date(timeIntervalSince1970: 10 * 86_400),
            using: StubIndexProvider(pointsBySymbol: ["GGG": points(currency: "GBP")]),
            in: context
        )

        XCTAssertEqual(result.importedCount, 0)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(try barCount(in: context), 0)
    }

    func testSuccessfulSyncHasNoFailureSummary() async throws {
        let context = PersistenceController(inMemory: true).container.viewContext
        let index = makeIndex("Delta", symbol: "DDD", currency: "GBP", in: context)
        try context.save()

        let result = try await MarketIndexSyncService().synchronise(
            indices: [index],
            from: Date(timeIntervalSince1970: 0),
            through: Date(timeIntervalSince1970: 10 * 86_400),
            using: StubIndexProvider(pointsBySymbol: ["DDD": points(currency: "GBP")]),
            in: context
        )

        XCTAssertEqual(result.importedCount, 2)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertNil(result.failureSummary)
    }

    func testFXRequestsCoverOnlyForeignIndexBarsInWindowWithMatchingReturnType() {
        let context = PersistenceController(inMemory: true).container.viewContext
        let usd = makeIndex("World", symbol: "WWW", currency: "USD", in: context)
        let gbp = makeIndex("UK", symbol: "UUU", currency: "GBP", in: context)

        func addBar(
            _ index: MarketIndex,
            day: Int,
            returnType: IndexReturnType = .price
        ) {
            _ = IndexPriceBar(
                context: context,
                marketIndex: index,
                tradingDate: Date(timeIntervalSince1970: Double(day) * 86_400),
                indexValue: 100,
                returnType: returnType,
                sourceIdentifier: "test"
            )
        }
        addBar(usd, day: 1)
        addBar(usd, day: 5)
        addBar(usd, day: 20)
        addBar(usd, day: 2, returnType: .totalReturn)
        addBar(gbp, day: 3)

        let requests = MarketIndexRefreshService.fxRequests(
            for: [usd, gbp],
            from: Date(timeIntervalSince1970: 0),
            through: Date(timeIntervalSince1970: 10 * 86_400)
        )

        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(Set(requests.map(\.currencyCode)), ["USD"])
    }

}
