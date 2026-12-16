import Foundation
import XCTest
@testable import Stockypoo

final class LondonStrategicEdgeProviderTests: XCTestCase {

    func testCSVParserHandlesQuotedFieldsAndEmbeddedCommas() {
        let csv = "date,open,name\n2026-12-01,123.4,\"Company, plc\"\n"
        let rows = LondonStrategicEdgeProvider.parseCSV(csv)

        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.last ?? [], ["2026-12-01", "123.4", "Company, plc"])
    }

    func testCSVParserHandlesEscapedQuotesAndCRLF() {
        let csv = "symbol,name\r\nABC,\"The \"\"Best\"\" Company\"\r\n"
        let rows = LondonStrategicEdgeProvider.parseCSV(csv)

        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.last ?? [], ["ABC", "The \"Best\" Company"])
    }

    func testForexCSVInvertsGBPUSDAndUsesSessionDateFromTime() {
        let csv = "\"time\",\"open\",\"high\",\"low\",\"close\",\"volume\",\"trades\"\n"
            + "\"2026-12-13 22:00:00\",1.30,1.31,1.29,1.25,0,100\n"
        let points = LondonStrategicEdgeProvider.parseForexCSV(csv)

        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points.first?.baseCurrencyCode, "USD")
        XCTAssertEqual(points.first?.quoteCurrencyCode, "GBP")
        XCTAssertEqual(points.first?.rate, Decimal(string: "0.8"))
        XCTAssertEqual(
            points.first?.rateDate,
            utcDate(year: 2026, month: 12, day: 14)
        )
    }

    func testForexCSVUsesExplicitDateColumnWhenAvailable() {
        let csv = "time,open,high,low,close,volume,trades,date\n"
            + "2026-12-13 22:00:00,1.30,1.31,1.29,1.25,0,100,2026-12-15\n"
        let points = LondonStrategicEdgeProvider.parseForexCSV(csv)

        XCTAssertEqual(
            points.first?.rateDate,
            utcDate(year: 2026, month: 12, day: 15)
        )
    }

    private func utcDate(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    func testIndexCSVParsesDailyUTCValuesWithoutDateColumn() {
        let csv = "\"time\",\"open\",\"high\",\"low\",\"close\",\"volume\",\"trades\"\n"
            + "\"2026-12-15 14:30:00\",7400,7450,7390,7425.5,0,1200\n"
        let points = LondonStrategicEdgeProvider.parseIndexCSV(csv, currencyCode: "USD")

        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points.first?.tradingDate, utcDate(year: 2026, month: 12, day: 15))
        XCTAssertEqual(points.first?.indexValue, Decimal(string: "7425.5"))
        XCTAssertEqual(points.first?.currencyCode, "USD")
    }

    func testIndexCSVUsesExplicitDateColumnAndSkipsInvalidValues() {
        let csv = "time,open,high,low,close,volume,trades,date\n"
            + "2026-12-15 14:30:00,7400,7450,7390,7425.5,0,1200,2026-12-16\n"
            + "2026-12-16 14:30:00,7400,7450,7390,0,0,1200,2026-12-16\n"
        let points = LondonStrategicEdgeProvider.parseIndexCSV(csv, currencyCode: "GBP")

        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points.first?.tradingDate, utcDate(year: 2026, month: 12, day: 16))
        XCTAssertEqual(points.first?.indexValue, Decimal(string: "7425.5"))
    }


    func testSharePriceCSVParsesDateColumn() throws {
        let csv = "date,open,high,low,close,volume\\n"
            + "2026-03-27,100,105,99,104,1200\\n"

        let points = try LondonStrategicEdgeProvider.parsePriceCSV(csv)

        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points.first?.tradingDate, utcDate(year: 2026, month: 3, day: 27))
        XCTAssertEqual(points.first?.closePrice, Decimal(104))
    }

    func testSharePriceCSVParsesTimeColumnUsingLondonDateDuringBST() throws {
        // 23:30 UTC on 29 March is already 00:30 on 30 March in London.
        let csv = "time,open,high,low,close,volume\\n"
            + "2026-03-29 23:30:00,100,105,99,104,1200\\n"

        let points = try LondonStrategicEdgeProvider.parsePriceCSV(csv)

        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points.first?.tradingDate, utcDate(year: 2026, month: 3, day: 30))
    }

    func testSharePriceCSVUsesLondonCalendarAcrossAutumnClockChange() throws {
        // Both UTC timestamps map to 25 October in London, either side of
        // the repeated 01:00 local hour when British Summer Time ends.
        let csv = "time,open,high,low,close,volume\\n"
            + "2026-10-25 00:30:00,100,105,99,104,1200\\n"
            + "2026-10-25 01:30:00,100,105,99,105,1300\\n"

        let points = try LondonStrategicEdgeProvider.parsePriceCSV(csv)

        XCTAssertEqual(points.count, 2)
        XCTAssertTrue(points.allSatisfy {
            $0.tradingDate == utcDate(year: 2026, month: 10, day: 25)
        })
    }

    func testLondonInstrumentUsesPenceAndCanonicalExchange() {
        let instrument = LondonStrategicEdgeInstrument(
            symbol: "VOD",
            name: "Vodafone Group plc",
            pairID: 100000001,
            isActive: true
        )

        XCTAssertEqual(instrument.currencyCode, "GBX")
        XCTAssertEqual(instrument.exchangeCode, StockExchange.londonStockExchange.rawValue)
        XCTAssertEqual(instrument.countryCode, CountryCode.unitedKingdom.rawValue)
        XCTAssertEqual(instrument.providerInstrumentID, "100000001")
    }
}
