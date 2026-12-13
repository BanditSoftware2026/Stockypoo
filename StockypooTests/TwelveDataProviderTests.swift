import Foundation
import XCTest
@testable import Stockypoo

final class TwelveDataProviderTests: XCTestCase {

    func testPenceCurrencyCodesRemainDistinctFromPounds() {
        XCTAssertEqual(MarketDataCurrencyCode.normalized("GBp"), "GBX")
        XCTAssertEqual(MarketDataCurrencyCode.normalized("GBX"), "GBX")
        XCTAssertEqual(MarketDataCurrencyCode.normalized("GBP"), "GBP")
        XCTAssertTrue(MarketDataCurrencyCode.isPence("GBp"))
        XCTAssertTrue(MarketDataCurrencyCode.isPence("GBX"))
        XCTAssertFalse(MarketDataCurrencyCode.isPence("GBP"))
    }

    func testHistoricalDateRangeIsSplitIntoTenYearWindows() {
        let start = utcDate(year: 2000, month: 1, day: 1)
        let end = utcDate(year: 2025, month: 12, day: 31)

        let ranges = TwelveDataProvider.requestDateRanges(
            from: start,
            through: end
        )

        XCTAssertEqual(ranges.count, 3)
        XCTAssertEqual(ranges[0].start, utcDate(year: 2000, month: 1, day: 1))
        XCTAssertEqual(ranges[0].end, utcDate(year: 2009, month: 12, day: 31))
        XCTAssertEqual(ranges[1].start, utcDate(year: 2010, month: 1, day: 1))
        XCTAssertEqual(ranges[1].end, utcDate(year: 2019, month: 12, day: 31))
        XCTAssertEqual(ranges[2].start, utcDate(year: 2020, month: 1, day: 1))
        XCTAssertEqual(ranges[2].end, end)
    }

    func testHistoricalDateRangeDoesNotCreateGapsOrOverlaps() {
        let start = utcDate(year: 2015, month: 6, day: 15)
        let end = utcDate(year: 2036, month: 3, day: 10)

        let ranges = TwelveDataProvider.requestDateRanges(
            from: start,
            through: end
        )

        XCTAssertEqual(ranges.count, 3)

        for index in 1..<ranges.count {
            let dayAfterPreviousEnd = Calendar.utc.date(
                byAdding: .day,
                value: 1,
                to: ranges[index - 1].end
            )

            XCTAssertEqual(ranges[index].start, dayAfterPreviousEnd)
        }

        XCTAssertEqual(ranges.first?.start, start)
        XCTAssertEqual(ranges.last?.end, end)
    }

    func testInvalidHistoricalDateRangeProducesNoWindows() {
        let start = utcDate(year: 2026, month: 1, day: 2)
        let end = utcDate(year: 2026, month: 1, day: 1)

        let ranges = TwelveDataProvider.requestDateRanges(
            from: start,
            through: end
        )

        XCTAssertTrue(ranges.isEmpty)
    }

    private func utcDate(year: Int, month: Int, day: Int) -> Date {
        Calendar.utc.date(
            from: DateComponents(year: year, month: month, day: day)
        )!
    }
}

private extension Calendar {
    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
}
