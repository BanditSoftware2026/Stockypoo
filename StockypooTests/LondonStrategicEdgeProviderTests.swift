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
