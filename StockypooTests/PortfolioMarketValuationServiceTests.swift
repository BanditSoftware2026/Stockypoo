import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class PortfolioMarketValuationServiceTests: XCTestCase {

    func testValuesGBPAndForeignCurrencyHoldings() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let ukStock = makeStock(in: context, symbol: "UK", currency: "GBP")
        let usStock = makeStock(in: context, symbol: "US", currency: "USD")
        makeHolding(in: context, portfolio: portfolio, stock: ukStock, quantity: 10, costBasis: 80)
        makeHolding(in: context, portfolio: portfolio, stock: usStock, quantity: 5, costBasis: 150)
        makePrice(in: context, stock: ukStock, date: utcDate(2026, 12, 8), close: 10, currency: "GBP")
        makePrice(in: context, stock: usStock, date: utcDate(2026, 12, 8), close: 40, currency: "USD")
        makeRate(in: context, date: utcDate(2026, 12, 9), base: "USD", quote: "GBP", value: "0.8")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertEqual(result.valuedHoldingCount, 2)
        XCTAssertEqual(result.totalMarketValueGBP, 260)
        XCTAssertEqual(result.totalUnrealisedGainLossGBP, 30)
        XCTAssertEqual(result.valuedCostBasisGBP, 230)
        XCTAssertFalse(result.hasIncompleteValuation)
    }

    func testValuesUSDTHoldingAtTheUSDollarRate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let bitcoin = makeStock(in: context, symbol: "BTCUSDT", currency: "USDT")
        makeHolding(in: context, portfolio: portfolio, stock: bitcoin, quantity: 2, costBasis: 100)
        makePrice(in: context, stock: bitcoin, date: utcDate(2026, 12, 8), close: 100, currency: "USDT")
        makeRate(in: context, date: utcDate(2026, 12, 9), base: "USD", quote: "GBP", value: "0.8")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertEqual(result.totalMarketValueGBP, 160)
        XCTAssertFalse(result.hasIncompleteValuation)
    }

    func testCryptoPriceOlderThanYesterdayIsStale() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let coin = makeStock(in: context, symbol: "COIN", currency: "GBP")
        coin.marketCode = "crypto"
        makeHolding(in: context, portfolio: portfolio, stock: coin, quantity: 1, costBasis: 10)
        makePrice(in: context, stock: coin, date: utcDate(2026, 12, 8), close: 10, currency: "GBP")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertEqual(result.holdings.first?.status, .stalePrice)
    }

    func testUsesLatestPriceOnOrBeforeValuationDate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "ABC", currency: "GBP")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 2, costBasis: 10)
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 8), close: 12, currency: "GBP")
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 12), close: 99, currency: "GBP")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertEqual(result.holdings.first?.pricePerShare, 12)
        XCTAssertEqual(result.holdings.first?.marketValueGBP, 24)
    }

    func testHistoricalValuationExcludesFutureTrades() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "ABC", currency: "GBP")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 15, costBasis: 200)
        let ledgerHoldingRequest: NSFetchRequest<Holding> = Holding.fetchRequest()
        ledgerHoldingRequest.predicate = NSPredicate(format: "portfolio == %@ AND stock == %@", portfolio, stock)
        let ledgerHolding = try XCTUnwrap(context.fetch(ledgerHoldingRequest).first)
        ledgerHolding.openingBalanceQuantityDecimal = .zero
        ledgerHolding.openingBalanceCostBasisGBPDecimal = .zero
        _ = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: .buy,
            quantity: 10,
            pricePerShare: 10,
            tradeCurrencyCode: "GBP",
            exchangeRateToGBP: 1,
            banditFeeGBP: 0,
            executedAt: utcDate(2026, 12, 1)
        )
        _ = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: .buy,
            quantity: 5,
            pricePerShare: 20,
            tradeCurrencyCode: "GBP",
            exchangeRateToGBP: 1,
            banditFeeGBP: 0,
            executedAt: utcDate(2026, 12, 12)
        )
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 8), close: 12, currency: "GBP")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertEqual(result.holdings.first?.quantity, 10)
        XCTAssertEqual(result.holdings.first?.costBasisGBP, 100)
        XCTAssertEqual(result.holdings.first?.marketValueGBP, 120)
    }

    func testOpeningBalanceDateControlsHistoricalSplitApplication() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "OPEN", currency: "GBP")
        let holding = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 40,
            averageCostPerShareGBP: Decimal(string: "2.5")!,
            openingBalanceAsOf: utcDate(2026, 12, 3)
        )
        holding.totalCostBasisGBP = 100
        _ = StockSplitEvent(
            context: context,
            stock: stock,
            effectiveDate: utcDate(2026, 12, 2),
            numerator: 4,
            denominator: 1,
            sourceIdentifier: "test-provider"
        )
        _ = StockSplitEvent(
            context: context,
            stock: stock,
            effectiveDate: utcDate(2026, 12, 5),
            numerator: 2,
            denominator: 1,
            sourceIdentifier: "test-provider"
        )
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 8), close: 3, currency: "GBP")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertEqual(result.holdings.first?.quantity, 80)
        XCTAssertEqual(result.holdings.first?.costBasisGBP, 100)
        XCTAssertEqual(result.holdings.first?.marketValueGBP, 240)
    }

    func testOpeningBalanceCreatedAfterValuationDateIsExcluded() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "NEW", currency: "GBP")
        _ = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 5,
            averageCostPerShareGBP: 10,
            openingBalanceAsOf: utcDate(2026, 12, 12)
        )
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 8), close: 12, currency: "GBP")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertTrue(result.holdings.isEmpty)
        XCTAssertEqual(result.totalMarketValueGBP, .zero)
        XCTAssertEqual(result.skippedHoldingCount, 0)
    }

    func testMissingOpeningDateIsReportedAsSkippedAndIncomplete() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "UNKNOWN", currency: "GBP")
        let holding = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 5,
            averageCostPerShareGBP: 10
        )
        holding.openingBalanceDate = nil
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 8), close: 12, currency: "GBP")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertTrue(result.holdings.isEmpty)
        XCTAssertEqual(result.skippedHoldingCount, 1)
        XCTAssertTrue(result.hasIncompleteValuation)
    }

    func testUnreviewedEstimatedOpeningDateIsReportedAsUncertain() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "ESTIMATED", currency: "GBP")
        let holding = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 5,
            averageCostPerShareGBP: 10,
            openingBalanceAsOf: utcDate(2026, 12, 2)
        )
        holding.needsOpeningBalanceDateReview = true

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertTrue(result.holdings.isEmpty)
        XCTAssertEqual(result.skippedHoldingCount, 1)
        XCTAssertTrue(result.hasIncompleteValuation)
    }

    func testHistoricalValuationExcludesHoldingWhoseFirstTradeIsInFuture() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "LATER", currency: "GBP")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 10, costBasis: 100)
        let holdingRequest: NSFetchRequest<Holding> = Holding.fetchRequest()
        holdingRequest.predicate = NSPredicate(format: "portfolio == %@ AND stock == %@", portfolio, stock)
        let ledgerHolding = try XCTUnwrap(context.fetch(holdingRequest).first)
        ledgerHolding.openingBalanceQuantityDecimal = .zero
        ledgerHolding.openingBalanceCostBasisGBPDecimal = .zero
        _ = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: .buy,
            quantity: 10,
            pricePerShare: 10,
            tradeCurrencyCode: "GBP",
            exchangeRateToGBP: 1,
            banditFeeGBP: 0,
            executedAt: utcDate(2026, 12, 12)
        )
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 8), close: 12, currency: "GBP")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertTrue(result.holdings.isEmpty)
        XCTAssertEqual(result.totalMarketValueGBP, .zero)
    }

    func testPriceTimestampLaterOnValuationDayIsIncluded() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "TODAY", currency: "GBP")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 2, costBasis: 10)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let lateSameDay = calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 10, hour: 18
        ))!
        makePrice(in: context, stock: stock, date: lateSameDay, close: 15, currency: "GBP")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertEqual(result.holdings.first?.priceDate, lateSameDay)
        XCTAssertEqual(result.holdings.first?.marketValueGBP, 30)
    }

    func testHoldingWithoutIdentityIsReportedAsSkippedAndIncomplete() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "BAD", currency: "GBP")
        let holding = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 2,
            averageCostPerShareGBP: 5
        )
        holding.id = nil
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 8), close: 10, currency: "GBP")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertTrue(result.holdings.isEmpty)
        XCTAssertEqual(result.skippedHoldingCount, 1)
        XCTAssertTrue(result.hasIncompleteValuation)
    }

    func testDuplicateHoldingsAreNotCountedTwice() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "DUP", currency: "GBP")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 2, costBasis: 10)
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 2, costBasis: 10)
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 8), close: 15, currency: "GBP")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertEqual(result.holdings.count, 1)
        XCTAssertEqual(result.skippedHoldingCount, 1)
        XCTAssertTrue(result.hasIncompleteValuation)
        XCTAssertEqual(result.totalMarketValueGBP, 30)
    }

    func testValuesGBpPriceInPounds() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "VOD", currency: "GBP")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 10, costBasis: 20)
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 8), close: Decimal(string: "252.5")!, currency: "GBp")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        let valuation = try XCTUnwrap(result.holdings.first)
        XCTAssertEqual(valuation.priceCurrencyCode, "GBP")
        XCTAssertEqual(valuation.pricePerShare, Decimal(string: "2.525"))
        XCTAssertEqual(valuation.marketValueGBP, Decimal(string: "25.25"))
    }

    func testNilAndZeroLatestClosesFallBackToEarlierPositiveClose() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "ABC", currency: "GBP")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 2, costBasis: 10)
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 7), close: 12, currency: "GBP")
        let invalidBar = DailyPriceBar(
            context: context,
            stock: stock,
            tradingDate: utcDate(2026, 12, 8),
            openPrice: 12,
            highPrice: 12,
            lowPrice: 12,
            closePrice: .zero,
            currencyCode: "GBP",
            sourceIdentifier: "test-provider"
        )
        invalidBar.closePrice = nil
        let zeroBar = DailyPriceBar(
            context: context,
            stock: stock,
            tradingDate: utcDate(2026, 12, 9),
            openPrice: 12,
            highPrice: 12,
            lowPrice: 12,
            closePrice: .zero,
            currencyCode: "GBP",
            sourceIdentifier: "test-provider"
        )
        zeroBar.closePrice = NSDecimalNumber.zero

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertEqual(result.holdings.first?.priceDate, utcDate(2026, 12, 7))
        XCTAssertEqual(result.holdings.first?.marketValueGBP, 24)
    }

    func testFlagsStalePricesButStillReturnsValuation() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "OLD", currency: "GBP")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 1, costBasis: 5)
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 1), close: 10, currency: "GBP")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            maximumPriceAgeDays: 7,
            in: context
        )

        XCTAssertEqual(result.holdings.first?.status, .stalePrice)
        XCTAssertEqual(result.holdings.first?.marketValueGBP, 10)
        XCTAssertEqual(result.staleHoldingCount, 1)
    }

    func testInvalidCurrencyCodeShowsItsActualError() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "BADFX", currency: "US")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 1, costBasis: 10)
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 8), close: 10, currency: "US")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        let valuation = try XCTUnwrap(result.holdings.first)
        XCTAssertEqual(valuation.status, .missingExchangeRate)
        XCTAssertTrue(valuation.message?.contains("not a valid currency code") == true)
    }

    func testReportsMissingPriceAndMissingExchangeRateSeparately() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let noPriceStock = makeStock(in: context, symbol: "AAA", currency: "GBP")
        let noRateStock = makeStock(in: context, symbol: "BBB", currency: "USD")
        makeHolding(in: context, portfolio: portfolio, stock: noPriceStock, quantity: 1, costBasis: 10)
        makeHolding(in: context, portfolio: portfolio, stock: noRateStock, quantity: 1, costBasis: 10)
        makePrice(in: context, stock: noRateStock, date: utcDate(2026, 12, 8), close: 10, currency: "USD")

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertEqual(result.missingPriceCount, 1)
        XCTAssertEqual(result.missingExchangeRateCount, 1)
        XCTAssertTrue(result.hasIncompleteValuation)
        XCTAssertNil(result.holdings.first(where: { $0.symbol == "AAA" })?.marketValueGBP)
        XCTAssertNil(result.holdings.first(where: { $0.symbol == "BBB" })?.marketValueGBP)
    }

    func testIgnoresHoldingsFromOtherPortfoliosAndZeroQuantities() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let otherPortfolio = makePortfolio(in: context, name: "Other")
        let stock = makeStock(in: context, symbol: "ABC", currency: "GBP")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 2, costBasis: 10)
        makeHolding(in: context, portfolio: otherPortfolio, stock: stock, quantity: 9, costBasis: 90)
        makeHolding(in: context, portfolio: portfolio, stock: makeStock(in: context, symbol: "ZERO", currency: "GBP"), quantity: 0, costBasis: 0)

        let result = try PortfolioMarketValuationService().calculate(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertEqual(result.holdings.count, 1)
        XCTAssertEqual(result.holdings.first?.quantity, 2)
    }

    private func makePortfolio(in context: NSManagedObjectContext, name: String = "Test") -> Portfolio {
        Portfolio(context: context, name: name, startingCapitalGBP: 1_000)
    }

    private func makeStock(in context: NSManagedObjectContext, symbol: String, currency: String) -> Stock {
        Stock(
            context: context,
            symbol: symbol,
            companyName: symbol + " Limited",
            exchangeCode: currency == "GBP" ? "LSE" : "NASDAQ",
            countryCode: currency == "GBP" ? "GB" : "US",
            currencyCode: currency
        )
    }

    private func makeHolding(
        in context: NSManagedObjectContext,
        portfolio: Portfolio,
        stock: Stock,
        quantity: Decimal,
        costBasis: Decimal
    ) {
        let holding = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: quantity,
            averageCostPerShareGBP: quantity == .zero ? .zero : costBasis / quantity,
            openingBalanceAsOf: utcDate(2026, 12, 1)
        )
        holding.totalCostBasisGBP = NSDecimalNumber(decimal: costBasis)
    }

    private func makePrice(
        in context: NSManagedObjectContext,
        stock: Stock,
        date: Date,
        close: Decimal,
        currency: String
    ) {
        DailyPriceBar(
            context: context,
            stock: stock,
            tradingDate: date,
            openPrice: close,
            highPrice: close,
            lowPrice: close,
            closePrice: close,
            currencyCode: currency,
            sourceIdentifier: "test-provider"
        )
    }

    private func makeRate(
        in context: NSManagedObjectContext,
        date: Date,
        base: String,
        quote: String,
        value: String
    ) {
        ExchangeRate(
            context: context,
            rateDate: date,
            baseCurrencyCode: base,
            quoteCurrencyCode: quote,
            rate: Decimal(string: value)!,
            sourceIdentifier: "test-provider"
        )
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}
