import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class MarketDataExchangeRateSyncServiceTests: XCTestCase {

    func testSynchroniseInsertsDailyUSDGBPRate() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.newBackgroundContext()
        let date = utcDate(year: 2026, month: 12, day: 10)
        let provider = StubExchangeRateProvider(points: [
            MarketDataExchangeRatePoint(
                rateDate: date,
                baseCurrencyCode: "USD",
                quoteCurrencyCode: "GBP",
                rate: Decimal(string: "0.79")!
            )
        ])

        let summary = try await MarketDataExchangeRateSyncService().synchronise(
            from: date,
            through: date,
            using: provider,
            in: context
        )

        let count = try await context.perform {
            let request = NSFetchRequest<ExchangeRate>(entityName: "ExchangeRate")
            return try context.count(for: request)
        }

        XCTAssertEqual(summary.importedCount, 1)
        XCTAssertEqual(summary.updatedCount, 0)
        XCTAssertEqual(count, 1)
    }

    func testSynchroniseUpdatesExistingRateInsteadOfDuplicatingIt() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.newBackgroundContext()
        let date = utcDate(year: 2026, month: 12, day: 10)

        try await context.perform {
            _ = ExchangeRate(
                context: context,
                rateDate: date,
                baseCurrencyCode: "USD",
                quoteCurrencyCode: "GBP",
                rate: Decimal(string: "0.78")!,
                sourceIdentifier: "london-strategic-edge"
            )
            try context.save()
        }

        let provider = StubExchangeRateProvider(points: [
            MarketDataExchangeRatePoint(
                rateDate: date,
                baseCurrencyCode: "USD",
                quoteCurrencyCode: "GBP",
                rate: Decimal(string: "0.79")!
            )
        ])

        let summary = try await MarketDataExchangeRateSyncService().synchronise(
            from: date,
            through: date,
            using: provider,
            in: context
        )

        let values = try await context.perform {
            let request = NSFetchRequest<ExchangeRate>(entityName: "ExchangeRate")
            let rates = try context.fetch(request)
            return rates.compactMap { $0.rate?.decimalValue }
        }

        XCTAssertEqual(summary.importedCount, 0)
        XCTAssertEqual(summary.updatedCount, 1)
        XCTAssertEqual(values.count, 1)
        XCTAssertEqual(values.first, Decimal(string: "0.79"))
    }

    func testSynchroniseHonoursHistoricalRangeWhenNewerRatesAreAlreadyStored() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.newBackgroundContext()
        let oldStart = utcDate(year: 2009, month: 9, day: 25)
        let historicalDate = utcDate(year: 2010, month: 3, day: 10)
        let latestDate = utcDate(year: 2026, month: 12, day: 10)

        try await context.perform {
            _ = ExchangeRate(
                context: context,
                rateDate: oldStart,
                baseCurrencyCode: "USD",
                quoteCurrencyCode: "GBP",
                rate: Decimal(string: "0.60")!,
                sourceIdentifier: "london-strategic-edge"
            )
            _ = ExchangeRate(
                context: context,
                rateDate: latestDate,
                baseCurrencyCode: "USD",
                quoteCurrencyCode: "GBP",
                rate: Decimal(string: "0.80")!,
                sourceIdentifier: "london-strategic-edge"
            )
            try context.save()
        }

        let provider = StubExchangeRateProvider(points: [
            MarketDataExchangeRatePoint(
                rateDate: historicalDate,
                baseCurrencyCode: "USD",
                quoteCurrencyCode: "GBP",
                rate: Decimal(string: "0.70")!
            )
        ])

        let summary = try await MarketDataExchangeRateSyncService().synchronise(
            from: historicalDate,
            through: historicalDate,
            using: provider,
            in: context
        )

        XCTAssertEqual(summary.importedCount, 1)
        XCTAssertEqual(summary.requestedRangeCount, 1)
    }

    func testRejectsInvalidDateRange() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.newBackgroundContext()
        let provider = StubExchangeRateProvider(points: [])
        let start = utcDate(year: 2026, month: 12, day: 11)
        let end = utcDate(year: 2026, month: 12, day: 10)

        do {
            _ = try await MarketDataExchangeRateSyncService().synchronise(
                from: start,
                through: end,
                using: provider,
                in: context
            )
            XCTFail("Expected an invalid date range error.")
        } catch let error as MarketDataSyncError {
            if case .invalidDateRange = error {
                return
            }
            XCTFail("Expected invalidDateRange, received \\(error)")
        }
    }

    private func utcDate(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}

private struct StubExchangeRateProvider: MarketDataExchangeRateProvider {
    let identifier = "london-strategic-edge"
    let points: [MarketDataExchangeRatePoint]

    init(points: [MarketDataExchangeRatePoint]) {
        self.points = points
    }

    func fetchDailyExchangeRates(
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataExchangeRatePoint] {
        points.filter { $0.rateDate >= startDate && $0.rateDate <= endDate }
    }
}
