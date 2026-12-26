import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class MarketDataStockSplitSyncServiceTests: XCTestCase {

    func testSplitEventsAreImportedAndCoveredRangesAreNotDownloadedAgain() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = Stock(
            context: context,
            symbol: "AAPL",
            companyName: "Apple Inc.",
            exchangeCode: "NASDAQ",
            countryCode: "US",
            currencyCode: "USD"
        )
        let effectiveDate = utcDate(year: 2020, month: 8, day: 31)
        let provider = SplitSyncStubProvider(events: [
            MarketDataStockSplitEvent(
                effectiveDate: effectiveDate,
                numerator: Decimal(4),
                denominator: Decimal(1)
            )
        ])
        let start = utcDate(year: 2019, month: 1, day: 1)
        let end = utcDate(year: 2026, month: 12, day: 1)

        let first = try await MarketDataStockSplitSyncService().synchronise(
            stock: stock,
            from: start,
            through: end,
            using: provider,
            in: context
        )

        XCTAssertEqual(first.imported.insertedCount, 1)
        XCTAssertEqual(provider.requestedRanges.count, 1)

        let eventRequest: NSFetchRequest<StockSplitEvent> = StockSplitEvent.fetchRequest()
        let storedEvents = try context.fetch(eventRequest)
        XCTAssertEqual(storedEvents.count, 1)
        XCTAssertEqual(storedEvents.first?.numerator, NSDecimalNumber(value: 4))
        XCTAssertEqual(storedEvents.first?.denominator, NSDecimalNumber(value: 1))

        provider.requestedRanges.removeAll()

        let second = try await MarketDataStockSplitSyncService().synchronise(
            stock: stock,
            from: utcDate(year: 2020, month: 1, day: 1),
            through: utcDate(year: 2025, month: 1, day: 1),
            using: provider,
            in: context
        )

        XCTAssertEqual(second.requestedRangeCount, 1)
        XCTAssertEqual(provider.requestedRanges.count, 1)
        XCTAssertEqual(
            provider.requestedRanges[0].start,
            utcDate(year: 2024, month: 12, day: 2)
        )
        XCTAssertEqual(
            provider.requestedRanges[0].end,
            utcDate(year: 2025, month: 1, day: 1)
        )
    }

    private func utcDate(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}

private final class SplitSyncStubProvider: MarketDataStockSplitProvider {
    let identifier = "split-sync-test-provider"
    let events: [MarketDataStockSplitEvent]
    var requestedRanges: [(start: Date, end: Date)] = []

    init(events: [MarketDataStockSplitEvent]) {
        self.events = events
    }

    func fetchStockSplits(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataStockSplitEvent] {
        requestedRanges.append((startDate, endDate))
        return events.filter {
            $0.effectiveDate >= startDate && $0.effectiveDate <= endDate
        }
    }
}
