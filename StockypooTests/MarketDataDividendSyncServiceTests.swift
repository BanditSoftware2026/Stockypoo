import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class MarketDataDividendSyncServiceTests: XCTestCase {

    func testFirstDividendSyncImportsEventsAndStoresSeparateCoverage() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let exDate = utcDate(year: 2026, month: 12, day: 8)
        let provider = DividendSyncStubProvider(events: [
            MarketDataDividendEvent(
                exDate: exDate,
                amountPerShare: Decimal(string: "0.42")!,
                currencyCode: "GBP",
                paymentDate: utcDate(year: 2027, month: 1, day: 8),
                recordDate: nil,
                eventTypeRawValue: "cash"
            )
        ])
        let start = utcDate(year: 2026, month: 1, day: 1)
        let end = utcDate(year: 2026, month: 12, day: 10)

        let result = try await MarketDataDividendSyncService().synchronise(
            stock: stock,
            from: start,
            through: end,
            using: provider,
            in: context
        )

        XCTAssertEqual(provider.requestedRanges.count, 1)
        XCTAssertEqual(provider.requestedRanges[0].start, start)
        XCTAssertEqual(provider.requestedRanges[0].end, end)
        XCTAssertEqual(result.imported.insertedCount, 1)

        let eventRequest = NSFetchRequest<MarketDividendEvent>(entityName: "MarketDividendEvent")
        let events = try context.fetch(eventRequest)
        XCTAssertEqual(events.count, 1)

        let stateRequest = NSFetchRequest<MarketDataSyncState>(entityName: "MarketDataSyncState")
        let states = try context.fetch(stateRequest)
        XCTAssertEqual(states.count, 1)
        XCTAssertEqual(states.first?.providerIdentifier, "dividend-sync-test-provider:dividends")
        XCTAssertEqual(states.first?.coveredFromDate, start)
        XCTAssertEqual(states.first?.coveredThroughDate, end)
    }

    func testDividendCoverageIsIndependentFromPriceCoverage() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let provider = DividendSyncStubProvider(events: [])
        let start = utcDate(year: 2026, month: 1, day: 1)
        let end = utcDate(year: 2026, month: 12, day: 10)

        _ = MarketDataSyncState(
            context: context,
            stock: stock,
            providerIdentifier: provider.identifier,
            coveredFromDate: start,
            coveredThroughDate: end
        )

        let result = try await MarketDataDividendSyncService().synchronise(
            stock: stock,
            from: start,
            through: end,
            using: provider,
            in: context
        )

        XCTAssertEqual(provider.requestedRanges.count, 1)
        XCTAssertEqual(result.requestedRangeCount, 1)

        let stateRequest = NSFetchRequest<MarketDataSyncState>(entityName: "MarketDataSyncState")
        let states = try context.fetch(stateRequest)
        XCTAssertEqual(states.count, 2)
    }

    func testAlreadyCoveredDividendRangeRefreshesItsRecentCorrectionWindow() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let provider = DividendSyncStubProvider(events: [])
        let start = utcDate(year: 2026, month: 1, day: 1)
        let end = utcDate(year: 2026, month: 12, day: 10)

        _ = try await MarketDataDividendSyncService().synchronise(
            stock: stock,
            from: start,
            through: end,
            using: provider,
            in: context
        )
        provider.requestedRanges.removeAll()

        let result = try await MarketDataDividendSyncService().synchronise(
            stock: stock,
            from: utcDate(year: 2026, month: 3, day: 1),
            through: utcDate(year: 2026, month: 9, day: 1),
            using: provider,
            in: context
        )

        XCTAssertEqual(result.requestedRangeCount, 1)
        XCTAssertEqual(provider.requestedRanges.count, 1)
        XCTAssertEqual(
            provider.requestedRanges[0].start,
            utcDate(year: 2026, month: 8, day: 2)
        )
        XCTAssertEqual(
            provider.requestedRanges[0].end,
            utcDate(year: 2026, month: 9, day: 1)
        )
    }


    func testForceRefreshBypassesFreshFullHistoryCoverage() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let provider = FullHistoryDividendSyncStubProvider(events: [])
        let start = utcDate(year: 2026, month: 1, day: 1)
        let end = utcDate(year: 2026, month: 12, day: 10)
        let syncedAt = utcDate(year: 2026, month: 12, day: 9)

        _ = MarketDataSyncState(
            context: context,
            stock: stock,
            providerIdentifier: provider.identifier + ":dividends",
            coveredFromDate: start,
            coveredThroughDate: end,
            lastSyncedAt: syncedAt
        )

        let result = try await MarketDataDividendSyncService().synchronise(
            stock: stock,
            from: start,
            through: end,
            using: provider,
            in: context,
            fetchedAt: syncedAt.addingTimeInterval(60),
            forceRefresh: true
        )

        XCTAssertEqual(provider.requestedRanges.count, 1)
        XCTAssertEqual(provider.requestedRanges[0].start, start)
        XCTAssertEqual(provider.requestedRanges[0].end, end)
        XCTAssertEqual(result.requestedRangeCount, 1)
    }

    func testFullHistoryCorporateActionCacheIsFreshFor24Hours() {
        let start = utcDate(year: 2026, month: 1, day: 1)
        let end = utcDate(year: 2026, month: 12, day: 10)
        let syncedAt = utcDate(year: 2026, month: 12, day: 10).addingTimeInterval(12 * 60 * 60)
        let asOf = syncedAt.addingTimeInterval(23 * 60 * 60)

        XCTAssertTrue(MarketDataSyncCoveragePlanner.isFreshlyCovered(
            requestedStartDate: start,
            requestedEndDate: end,
            coveredFromDate: start,
            coveredThroughDate: end,
            lastSyncedAt: syncedAt,
            asOf: asOf
        ))
    }

    func testFullHistoryCorporateActionCacheExpiresAfterSevenDays() {
        let start = utcDate(year: 2026, month: 1, day: 1)
        let end = utcDate(year: 2026, month: 12, day: 10)
        let syncedAt = utcDate(year: 2026, month: 12, day: 9)
        let asOf = syncedAt.addingTimeInterval(8 * 24 * 60 * 60)

        XCTAssertFalse(MarketDataSyncCoveragePlanner.isFreshlyCovered(
            requestedStartDate: start,
            requestedEndDate: end,
            coveredFromDate: start,
            coveredThroughDate: end,
            lastSyncedAt: syncedAt,
            asOf: asOf
        ))
    }

    func testFullHistoryCorporateActionCacheDoesNotHideMissingHistory() {
        let requestedStart = utcDate(year: 2025, month: 1, day: 1)
        let end = utcDate(year: 2026, month: 12, day: 10)
        let syncedAt = utcDate(year: 2026, month: 12, day: 10)

        XCTAssertFalse(MarketDataSyncCoveragePlanner.isFreshlyCovered(
            requestedStartDate: requestedStart,
            requestedEndDate: end,
            coveredFromDate: utcDate(year: 2026, month: 1, day: 1),
            coveredThroughDate: end,
            lastSyncedAt: syncedAt,
            asOf: syncedAt.addingTimeInterval(60)
        ))
    }

    func testCoveragePlannerFillsRequestedRangeBeforeExistingCoverage() {
        let ranges = MarketDataSyncCoveragePlanner.ranges(
            requestedStartDate: utcDate(year: 2025, month: 1, day: 1),
            requestedEndDate: utcDate(year: 2025, month: 6, day: 30),
            coveredFromDate: utcDate(year: 2026, month: 1, day: 1),
            coveredThroughDate: utcDate(year: 2026, month: 6, day: 30),
            asOf: utcDate(year: 2026, month: 12, day: 31),
            correctionLookbackDays: 30
        )

        XCTAssertEqual(ranges, [
            MarketDataDateRange(
                start: utcDate(year: 2025, month: 1, day: 1),
                end: utcDate(year: 2026, month: 1, day: 1)
            )
        ])
    }

    func testCoveragePlannerFillsGapWhenRequestStartsAfterExistingCoverage() {
        let ranges = MarketDataSyncCoveragePlanner.ranges(
            requestedStartDate: utcDate(year: 2026, month: 9, day: 1),
            requestedEndDate: utcDate(year: 2026, month: 12, day: 1),
            coveredFromDate: utcDate(year: 2026, month: 1, day: 1),
            coveredThroughDate: utcDate(year: 2026, month: 6, day: 30),
            asOf: utcDate(year: 2026, month: 12, day: 31),
            correctionLookbackDays: 30
        )

        XCTAssertEqual(ranges, [
            MarketDataDateRange(
                start: utcDate(year: 2026, month: 5, day: 31),
                end: utcDate(year: 2026, month: 12, day: 1)
            )
        ])
    }

    func testCoveragePlannerRefreshesRecentPartOfAnAlreadyCoveredRange() {
        let ranges = MarketDataSyncCoveragePlanner.ranges(
            requestedStartDate: utcDate(year: 2026, month: 2, day: 1),
            requestedEndDate: utcDate(year: 2026, month: 5, day: 1),
            coveredFromDate: utcDate(year: 2026, month: 1, day: 1),
            coveredThroughDate: utcDate(year: 2026, month: 6, day: 30),
            asOf: utcDate(year: 2026, month: 12, day: 31),
            correctionLookbackDays: 30
        )

        XCTAssertEqual(ranges, [
            MarketDataDateRange(
                start: utcDate(year: 2026, month: 4, day: 1),
                end: utcDate(year: 2026, month: 5, day: 1)
            )
        ])
    }

    func testCoveragePlannerSeparatesUncoveredRangesAroundExistingCoverage() {
        let ranges = MarketDataSyncCoveragePlanner.ranges(
            requestedStartDate: utcDate(year: 2025, month: 12, day: 1),
            requestedEndDate: utcDate(year: 2026, month: 9, day: 1),
            coveredFromDate: utcDate(year: 2026, month: 1, day: 1),
            coveredThroughDate: utcDate(year: 2026, month: 6, day: 30),
            asOf: utcDate(year: 2026, month: 12, day: 31),
            correctionLookbackDays: 30
        )

        XCTAssertEqual(ranges, [
            MarketDataDateRange(
                start: utcDate(year: 2025, month: 12, day: 1),
                end: utcDate(year: 2026, month: 1, day: 1)
            ),
            MarketDataDateRange(
                start: utcDate(year: 2026, month: 5, day: 31),
                end: utcDate(year: 2026, month: 9, day: 1)
            )
        ])
    }

    func testFutureDatesAreRefetchedAndNeverMarkedAsCovered() {
        let start = utcDate(year: 2026, month: 12, day: 1)
        let end = utcDate(year: 2027, month: 3, day: 1)
        let today = utcDate(year: 2026, month: 12, day: 31)

        let ranges = MarketDataSyncCoveragePlanner.ranges(
            requestedStartDate: start,
            requestedEndDate: end,
            coveredFromDate: utcDate(year: 2026, month: 1, day: 1),
            coveredThroughDate: today,
            asOf: today,
            correctionLookbackDays: 30
        )

        XCTAssertEqual(ranges, [
            MarketDataDateRange(
                start: utcDate(year: 2026, month: 12, day: 1),
                end: today
            ),
            MarketDataDateRange(
                start: utcDate(year: 2027, month: 1, day: 1),
                end: end
            )
        ])

        let bounds = MarketDataSyncCoveragePlanner.coveredBounds(
            requestedStartDate: start,
            requestedEndDate: end,
            existingFrom: utcDate(year: 2026, month: 1, day: 1),
            existingThrough: today,
            asOf: today
        )
        XCTAssertEqual(bounds?.through, today)
    }

    func testLegacyFutureCoverageIsClampedAndFutureRangeIsRefetched() {
        let today = utcDate(year: 2026, month: 12, day: 31)
        let ranges = MarketDataSyncCoveragePlanner.ranges(
            requestedStartDate: utcDate(year: 2026, month: 1, day: 1),
            requestedEndDate: utcDate(year: 2027, month: 3, day: 1),
            coveredFromDate: utcDate(year: 2026, month: 1, day: 1),
            coveredThroughDate: utcDate(year: 2027, month: 3, day: 1),
            asOf: today,
            correctionLookbackDays: 30
        )

        XCTAssertEqual(ranges, [
            MarketDataDateRange(
                start: utcDate(year: 2026, month: 12, day: 1),
                end: today
            ),
            MarketDataDateRange(
                start: utcDate(year: 2027, month: 1, day: 1),
                end: utcDate(year: 2027, month: 3, day: 1)
            )
        ])

        let bounds = MarketDataSyncCoveragePlanner.coveredBounds(
            requestedStartDate: utcDate(year: 2026, month: 1, day: 1),
            requestedEndDate: utcDate(year: 2027, month: 3, day: 1),
            existingFrom: utcDate(year: 2026, month: 1, day: 1),
            existingThrough: utcDate(year: 2027, month: 3, day: 1),
            asOf: today
        )
        XCTAssertEqual(bounds?.through, today)
    }

    func testSyncRegistryRejectsOverlapAndInvalidatesInFlightWork() throws {
        let key = "registry-test-\(UUID().uuidString)"
        let firstToken = try MarketDataSyncInFlightRegistry.acquire(key: key)

        XCTAssertThrowsError(try MarketDataSyncInFlightRegistry.acquire(key: key))
        XCTAssertTrue(MarketDataSyncInFlightRegistry.isCurrent(firstToken, for: key))

        MarketDataSyncInFlightRegistry.invalidateAll()
        XCTAssertFalse(MarketDataSyncInFlightRegistry.isCurrent(firstToken, for: key))

        let secondToken = try MarketDataSyncInFlightRegistry.acquire(key: key)
        MarketDataSyncInFlightRegistry.release(firstToken, for: key)
        XCTAssertTrue(MarketDataSyncInFlightRegistry.isCurrent(secondToken, for: key))
        MarketDataSyncInFlightRegistry.release(secondToken, for: key)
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

    private func utcDate(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}

private class DividendSyncStubProvider: MarketDataProvider {
    let identifier = "dividend-sync-test-provider"
    let events: [MarketDataDividendEvent]
    var requestedRanges: [(start: Date, end: Date)] = []

    init(events: [MarketDataDividendEvent]) {
        self.events = events
    }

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
        requestedRanges.append((startDate, endDate))
        return events.filter { $0.exDate >= startDate && $0.exDate <= endDate }
    }
}

private final class FullHistoryDividendSyncStubProvider: DividendSyncStubProvider,
    MarketDataFullHistoryCorporateActionsProvider { }
