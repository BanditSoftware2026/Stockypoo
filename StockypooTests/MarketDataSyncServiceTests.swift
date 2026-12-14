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

        let stateRequest = NSFetchRequest<MarketDataSyncState>(
            entityName: "MarketDataSyncState"
        )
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
