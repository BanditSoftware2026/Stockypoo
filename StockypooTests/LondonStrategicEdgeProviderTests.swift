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

    func testDividendReferenceCSVParsesUKPenceAndAllRelevantDates() throws {
        let csv = "\"id\",\"symbol\",\"effective_date\",\"declaration_date\",\"record_date\",\"payment_date\",\"dividend_amount\",\"currency\",\"dividend_type\"\n"
            + "1,\"LLOY\",\"2026-04-16\",\"2026-02-26\",\"2026-04-17\",\"2026-05-20\",2.43,\"GBX\",\"Final\"\n"
            + "2,\"LLOY\",\"2026-08-13\",\"2026-07-30\",\\N,\\N,1.58,\"GBX\",\"Interim\"\n"

        let events = try LondonStrategicEdgeProvider.parseDividendCSV(csv)

        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0].exDate, utcDate(year: 2026, month: 4, day: 16))
        XCTAssertEqual(events[0].amountPerShare, Decimal(string: "2.43"))
        XCTAssertEqual(events[0].currencyCode, "GBX")
        XCTAssertEqual(events[0].recordDate, utcDate(year: 2026, month: 4, day: 17))
        XCTAssertEqual(events[0].paymentDate, utcDate(year: 2026, month: 5, day: 20))
        XCTAssertEqual(events[0].eventTypeRawValue, "cash")
        XCTAssertNil(events[1].recordDate)
        XCTAssertNil(events[1].paymentDate)
    }

    func testDividendReferenceCSVNormalizesCashDividendCodeAndRetainsForeignCurrency() throws {
        let csv = "symbol,effective_date,dividend_amount,currency,dividend_type\n"
            + "NWG,2018-08-23,0.052746,USD,CD\n"

        let events = try LondonStrategicEdgeProvider.parseDividendCSV(csv, fallbackCurrencyCode: "GBX")

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].amountPerShare, Decimal(string: "0.052746"))
        XCTAssertEqual(events[0].currencyCode, "USD")
        XCTAssertEqual(events[0].eventTypeRawValue, "cash")
    }

    func testDividendReferenceCSVUsesInstrumentCurrencyWhenProviderCurrencyIsNull() throws {
        let csv = "symbol,effective_date,dividend_amount,currency\n"
            + "LLOY,2026-04-16,2.43,\\N\n"

        let events = try LondonStrategicEdgeProvider.parseDividendCSV(
            csv,
            fallbackCurrencyCode: "GBX"
        )

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.currencyCode, "GBX")
    }

    func testStockSplitReferenceCSVConvertsOldAndNewSharesToStockypooRatio() throws {
        let csv = "\"id\",\"symbol\",\"effective_date\",\"split_from\",\"split_to\"\n"
            + "1,\"ABC\",\"2026-06-01\",1,5\n"
            + "2,\"ABC\",\"2026-09-01\",10,1\n"

        let events = try LondonStrategicEdgeProvider.parseStockSplitCSV(csv)

        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0].effectiveDate, utcDate(year: 2026, month: 6, day: 1))
        XCTAssertEqual(events[0].numerator, Decimal(5))
        XCTAssertEqual(events[0].denominator, Decimal(1))
        XCTAssertEqual(events[1].numerator, Decimal(1))
        XCTAssertEqual(events[1].denominator, Decimal(10))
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
        let csv = "date,open,high,low,close,volume\n"
            + "2026-03-27,100,105,99,104,1200\n"

        let points = try LondonStrategicEdgeProvider.parsePriceCSV(csv)

        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points.first?.tradingDate, utcDate(year: 2026, month: 3, day: 27))
        XCTAssertEqual(points.first?.closePrice, Decimal(104))
    }

    func testSharePriceCSVParsesTimeColumnUsingLondonDateDuringBST() throws {
        // 23:30 UTC on 29 March is already 00:30 on 30 March in London.
        let csv = "time,open,high,low,close,volume\n"
            + "2026-03-29 23:30:00,100,105,99,104,1200\n"

        let points = try LondonStrategicEdgeProvider.parsePriceCSV(csv)

        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points.first?.tradingDate, utcDate(year: 2026, month: 3, day: 30))
    }

    func testSharePriceCSVUsesLondonCalendarAcrossAutumnClockChange() throws {
        // Both UTC timestamps map to 25 October in London, either side of
        // the repeated 01:00 local hour when British Summer Time ends.
        let csv = "time,open,high,low,close,volume\n"
            + "2026-10-25 00:30:00,100,105,99,104,1200\n"
            + "2026-10-25 01:30:00,100,105,99,105,1300\n"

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

    func testLondonLineKeepsNonSterlingCurrency() {
        var instrument = LondonStrategicEdgeInstrument(
            symbol: "WETF",
            name: "BNP PARIBAS EASY MSCI WORLD UCITS ETF",
            pairID: 1000010246,
            isActive: true
        )
        instrument.quotedCurrency = "USD"
        XCTAssertEqual(instrument.currencyCode, "USD")

        instrument.quotedCurrency = "GBP"
        XCTAssertEqual(instrument.currencyCode, "GBX")
    }

    func testLegacyExchangeCodesMapToMarkets() {
        XCTAssertEqual(LondonStrategicEdgeMarket(exchangeCode: "AIM"), .ukStocks)
        XCTAssertEqual(LondonStrategicEdgeMarket(exchangeCode: "NASDAQ"), .usStocks)
        XCTAssertNil(LondonStrategicEdgeMarket(exchangeCode: "TSX"))
    }

    func testUSPricesKeepDollarCurrency() throws {
        let csv = "date,open,high,low,close\n2026-12-18,1,2,1,2\n"
        let points = try LondonStrategicEdgeProvider.parsePriceCSV(
            csv, currencyCode: LondonStrategicEdgeMarket.usStocks.currencyCode
        )
        XCTAssertEqual(points.first?.currencyCode, "USD")
    }
    
    func testDirectForexPairIsNotInverted() {
        let points = LondonStrategicEdgeProvider.parseForexCSV(
            "date,close\n2026-12-18,0.5\n", base: "CAD", quote: "GBP", inverted: false
        )
        XCTAssertEqual(points.first?.rate, Decimal(string: "0.5"))
        XCTAssertEqual(points.first?.baseCurrencyCode, "CAD")
    }
    func testCommoditiesUseQuoteCurrencyAndHaveNoCountry() {
        let gold = LondonStrategicEdgeInstrument(
            symbol: "XAU/USD", name: "Gold", pairID: 20000000001, isActive: true, market: .commodities
        )
        let silverInEuros = LondonStrategicEdgeInstrument(
            symbol: "XAG/EUR", name: "Silver", pairID: 2, isActive: true, market: .commodities
        )

        XCTAssertEqual(gold.currencyCode, "USD")
        XCTAssertEqual(silverInEuros.currencyCode, "EUR")
        XCTAssertEqual(gold.countryCode, "")
        XCTAssertEqual(gold.assetType, .commodity)
        XCTAssertEqual(gold.exchangeCode, "COMMODITY")
        XCTAssertEqual(LondonStrategicEdgeMarket(exchangeCode: "COMMODITY"), .commodities)
    }

    func testCommoditiesHaveNoDividendsOrSplits() async throws {
        let instrument = MarketDataInstrument(
            stockID: UUID(), symbol: "XAU/USD", exchangeCode: "COMMODITY", currencyCode: "USD",
            providerInstrumentID: "20000000001", marketCode: "commodities"
        )
        let provider = LondonStrategicEdgeProvider(apiKey: "unused")
        let now = Date()

        let dividends = try await provider.fetchDividendEvents(for: instrument, from: now, through: now)
        let splits = try await provider.fetchStockSplits(for: instrument, from: now, through: now)

        XCTAssertTrue(dividends.isEmpty)
        XCTAssertTrue(splits.isEmpty)
    }

    func testCryptoUsesQuoteCurrencyAndHasNoCountry() {
        let bitcoin = LondonStrategicEdgeInstrument(
            symbol: "BTCUSDT",
            name: "Bitcoin / Tether",
            pairID: 30000000001,
            isActive: true,
            market: .crypto,
            quotedCurrency: "USDT"
        )
        let ethereum = LondonStrategicEdgeInstrument(
            symbol: "ETHBTC",
            name: "Ethereum / Bitcoin",
            pairID: 30000000002,
            isActive: true,
            market: .crypto
        )

        XCTAssertEqual(bitcoin.currencyCode, "USDT")
        XCTAssertEqual(ethereum.currencyCode, "BTC")
        XCTAssertEqual(bitcoin.countryCode, "")
        XCTAssertEqual(bitcoin.assetType, .crypto)
        XCTAssertEqual(bitcoin.exchangeCode, "CRYPTO")
        XCTAssertEqual(LondonStrategicEdgeMarket(exchangeCode: "CRYPTO"), .crypto)
        XCTAssertEqual(LondonStrategicEdgeMarket.crypto.currencyCode, "")
        XCTAssertEqual(
            LondonStrategicEdgeInstrument.currencyCode(forSymbol: "BTCXYZ", market: .crypto),
            ""
        )
    }

    func testCryptoDailyCSVPreservesFractionalCoinVolume() throws {
        let csv = "date,open,high,low,close,volume_coin\n"
            + "2026-12-30,87000,88000,86000,87500,112.61536\n"

        let points = try LondonStrategicEdgeProvider.parsePriceCSV(
            csv,
            currencyCode: "USDT",
            quantityUnits: "coin"
        )

        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points.first?.volumeCoin, Decimal(string: "112.61536"))
        XCTAssertEqual(points.first?.currencyCode, "USDT")
    }

    func testUnitWordsAreNotReadAsCurrencies() {
        XCTAssertNil(LondonStrategicEdgeInstrument.quotedCurrency(unit: "pence", currency: nil))
        XCTAssertEqual(
            LondonStrategicEdgeInstrument.quotedCurrency(unit: nil, currency: "usdt"),
            "USDT"
        )
    }

    func testCryptoExportWithOnlyATimeColumnIsParsed() throws {
        let csv = "\"time\",\"open\",\"high\",\"low\",\"close\",\"volume\",\"trades\"\n"
            + "\"2026-11-16 00:00:00\",65351.05,65392.01,64672.55,64924.01,929.45591,170809\n"

        let points = try LondonStrategicEdgeProvider.parsePriceCSV(
            csv, currencyCode: "USDT", quantityUnits: "coin"
        )

        XCTAssertEqual(points.first?.tradingDate, Date(timeIntervalSince1970: 1_794_787_200))
        XCTAssertEqual(points.first?.volumeCoin, Decimal(string: "929.45591"))
    }

    func testCryptoHasNoDividendsOrSplits() async throws {
        let instrument = MarketDataInstrument(
            stockID: UUID(), symbol: "BTCUSDT", exchangeCode: "CRYPTO", currencyCode: "USDT",
            providerInstrumentID: "30000000001", marketCode: "crypto"
        )
        let provider = LondonStrategicEdgeProvider(apiKey: "unused")
        let now = Date()

        let dividends = try await provider.fetchDividendEvents(for: instrument, from: now, through: now)
        let splits = try await provider.fetchStockSplits(for: instrument, from: now, through: now)

        XCTAssertTrue(dividends.isEmpty)
        XCTAssertTrue(splits.isEmpty)
    }

    func testPairSplitsAreReadForTheMatchingPairOnly() throws {
        let json = """
        {"pairs":[
        {"pair_id":1,"symbol":"RY","splits":[
          {"date":"2006-03-23","price_factor":0.5,"type":"split","volume_factor":2.0}]},
        {"pair_id":2,"symbol":"TLRY","splits":[
          {"date":"2025-12-02","price_factor":10.0,"type":"consolidation","volume_factor":0.1}]},
        {"pair_id":3,"symbol":"FURY","splits":[
          {"date":"2020-10-09","price_factor":1.4285714285714286,"type":"consolidation","volume_factor":0.7}]}
        ]}
        """
        let data = Data(json.utf8)

        let ry = try XCTUnwrap(LondonStrategicEdgeProvider.stockSplits(fromPairsJSON: data, pairID: 1))
        XCTAssertEqual(ry.count, 1)
        XCTAssertEqual(ry[0].ratio, 2)

        let tlry = try XCTUnwrap(LondonStrategicEdgeProvider.stockSplits(fromPairsJSON: data, pairID: 2))
        XCTAssertEqual(tlry[0].numerator, 1)
        XCTAssertEqual(tlry[0].denominator, 10)

        let fury = try XCTUnwrap(LondonStrategicEdgeProvider.stockSplits(fromPairsJSON: data, pairID: 3))
        XCTAssertEqual(fury[0].numerator, 7)
        XCTAssertEqual(fury[0].denominator, 10)

        XCTAssertNil(try LondonStrategicEdgeProvider.stockSplits(fromPairsJSON: data, pairID: 99))
    }

    func testPairBonusIssueWithoutASimpleRatioIsKept() throws {
        let json = """
        {"pairs":[{"pair_id":1,"symbol":"EXA","splits":[
          {"date":"2026-08-07","price_factor":0.24745738,"type":"bonus_issue","volume_factor":4.0411}]}]}
        """

        let events = try XCTUnwrap(
            LondonStrategicEdgeProvider.stockSplits(fromPairsJSON: Data(json.utf8), pairID: 1)
        )

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.numerator, Decimal(string: "4.0411"))
        XCTAssertEqual(events.first?.denominator, 1)
        XCTAssertEqual(events.first?.actionTypeRawValue, "bonus_issue")
    }

    func testActionTypeUsesTheLabelThenTheRatio() {
        XCTAssertEqual(StockSplitActionType(providerValue: "bonus_shares", ratio: 2), .bonusIssue)
        XCTAssertEqual(StockSplitActionType(providerValue: nil, ratio: Decimal(19) / 25), .consolidation)
        XCTAssertEqual(StockSplitActionType(providerValue: nil, ratio: 4), .split)
    }

    func testEuropeanSharesKeepTheirQuotedCurrency() throws {
        let json = """
        {"pairs":[{"active":true,"name":"ASML Holding NV","pair_id":25000000036,"symbol":"ASML",
        "stock_details":{"currency":"EUR","price_unit":"EUR"}},
        {"active":true,"name":"Example ASA","pair_id":25000000999,"symbol":"EXA",
        "stock_details":{"currency":"nok","price_unit":"NOK"}}]}
        """
        let decoded = try JSONDecoder().decode(
            LondonStrategicEdgeProvider.PairSearchResponse.self, from: Data(json.utf8)
        )
        let pairs = try XCTUnwrap(decoded.pairs)

        let asml = LondonStrategicEdgeInstrument(
            symbol: "ASML", name: "ASML", pairID: 1, isActive: true, market: .euStocks,
            quotedCurrency: LondonStrategicEdgeInstrument.quotedCurrency(
                unit: pairs[0].stockDetails?.priceUnit, currency: pairs[0].stockDetails?.currency
            )
        )
        let norwegian = LondonStrategicEdgeInstrument(
            symbol: "EXA", name: "Example", pairID: 2, isActive: true, market: .euStocks,
            quotedCurrency: LondonStrategicEdgeInstrument.quotedCurrency(
                unit: pairs[1].stockDetails?.priceUnit, currency: pairs[1].stockDetails?.currency
            )
        )

        XCTAssertEqual(asml.currencyCode, "EUR")
        XCTAssertEqual(norwegian.currencyCode, "NOK")
        XCTAssertEqual(
            LondonStrategicEdgeInstrument.quotedCurrency(unit: "EUR", currency: "nok"),
            "NOK"
        )
        XCTAssertEqual(norwegian.countryCode, "")
        XCTAssertEqual(norwegian.assetType, .stock)
        XCTAssertEqual(LondonStrategicEdgeMarket(exchangeCode: "EU"), .euStocks)
    }

}

final class LondonStrategicEdgeEmptyDividendTests: XCTestCase {

    func testStatusNoneWithZeroCountIsAnEmptyCatalogue() throws {
        let actions = try LondonStrategicEdgeCorporateActionsParser.parse([
            "dividends": ["status": "none", "count": 0, "unit": "USD"],
            "splits": [[String: Any]]()
        ])

        XCTAssertTrue(actions.dividends.isEmpty)
        XCTAssertTrue(actions.splits.isEmpty)
    }

    func testStatusNoneWithACountIsStillRejected() {
        XCTAssertThrowsError(
            try LondonStrategicEdgeCorporateActionsParser.parse([
                "dividends": ["status": "none", "count": 1, "unit": "USD"],
                "splits": [[String: Any]]()
            ])
        )
    }
}

final class LondonStrategicEdgeCryptoSearchTests: XCTestCase {

    func testSearchOffersOnlyDollarAndTetherQuotes() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CryptoPairsStub.self]
        let provider = LondonStrategicEdgeProvider(
            apiKey: "crypto-search-test",
            session: URLSession(configuration: configuration)
        )

        let results = try await provider.searchInstruments(matching: "eth", market: .crypto)

        XCTAssertEqual(results.map(\.symbol), ["ETHUSDT", "ETH/USD"])
    }
}

private final class CryptoPairsStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { return }
        let json = """
        {"pairs":[
        {"name":"Ethereum","pair_id":1,"symbol":"ETHUSDT"},
        {"name":"Ethereum","pair_id":2,"symbol":"ETHBTC"},
        {"name":"Ethereum","pair_id":3,"symbol":"ETH/USD"}]}
        """
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}


final class LondonStrategicEdgeForexRequestTests: XCTestCase {

    func testForexRequestsNameThePairInBothDirections() async throws {
        ForexSymbolRecorder.symbols = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ForexSymbolRecorder.self]
        let provider = LondonStrategicEdgeProvider(
            apiKey: "forex-test",
            session: URLSession(configuration: configuration)
        )

        // The stub returns no candles, so the lookup ends in an error after
        // trying the pair both ways round.
        _ = try? await provider.fetchDailyExchangeRates(
            base: "USD", quote: "GBP",
            from: Date(timeIntervalSince1970: 1_790_000_000),
            through: Date(timeIntervalSince1970: 1_790_000_000)
        )

        XCTAssertEqual(ForexSymbolRecorder.symbols, ["GBP_USD", "USD_GBP"])
    }
}

/// Records each requested symbol and answers with a header-only CSV.
private final class ForexSymbolRecorder: URLProtocol {
    static var symbols: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        if let symbol = items?.first(where: { $0.name == "symbol" })?.value {
            Self.symbols.append(symbol)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("time,close\n".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class LondonStrategicEdgeConnectionTests: XCTestCase {

    func testConnectionAcceptsAKeyWithoutUKSharesOrCrypto() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [USOnlyUsageStub.self]
        let provider = LondonStrategicEdgeProvider(
            apiKey: "usage-test",
            session: URLSession(configuration: configuration)
        )

        let message = try await provider.testConnection()

        XCTAssertTrue(message.contains("US shares"))
        XCTAssertFalse(message.contains("UK shares"))
    }
}

private final class USOnlyUsageStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"plan":"free","markets":["us_stocks"]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
