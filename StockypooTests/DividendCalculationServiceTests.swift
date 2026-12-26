import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class DividendCalculationServiceTests: XCTestCase {

    func testDividendEntitlementIncludesSharesCreatedByStockSplit() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)
        let exDate = utcDate(year: 2026, month: 12, day: 10)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10,
            executedAt: utcDate(year: 2026, month: 12, day: 1, hour: 10)
        )
        _ = StockSplitEvent(
            context: context,
            stock: stock,
            effectiveDate: utcDate(year: 2026, month: 12, day: 5),
            numerator: 4,
            denominator: 1,
            sourceIdentifier: "test-provider"
        )

        let event = makeDividendEvent(in: context, stock: stock, exDate: exDate)
        makeRate(
            in: context,
            date: utcDate(year: 2027, month: 1, day: 8),
            base: "USD",
            quote: "GBP",
            value: "1"
        )

        let result = try DividendCalculationService().calculate(
            event: event,
            for: portfolio,
            in: context
        )

        XCTAssertEqual(result.sharesHeld, 40)
        XCTAssertEqual(result.grossAmount, Decimal(string: "16.8")!)
    }

    func testOpeningBalanceAndTradeReplayIncludeSplitEffectiveOnExDate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let exDate = utcDate(year: 2026, month: 12, day: 10)

        let openingPortfolio = makePortfolio(in: context, name: "Opening")
        let openingHolding = Holding(
            context: context,
            portfolio: openingPortfolio,
            stock: stock,
            quantity: 10,
            averageCostPerShareGBP: 5,
            openingBalanceAsOf: utcDate(year: 2026, month: 12, day: 1)
        )

        let tradePortfolio = makePortfolio(in: context, name: "Trades")
        _ = makeTrade(
            in: context,
            portfolio: tradePortfolio,
            stock: stock,
            type: .buy,
            quantity: 10,
            executedAt: utcDate(year: 2026, month: 12, day: 1, hour: 10)
        )

        _ = StockSplitEvent(
            context: context,
            stock: stock,
            effectiveDate: utcDate(year: 2026, month: 12, day: 10, hour: 12),
            numerator: 2,
            denominator: 1,
            sourceIdentifier: "test-provider"
        )

        let openingShares = try InvestmentShareHistory().sharesHeld(
            by: openingPortfolio,
            in: stock,
            before: exDate,
            in: context
        )
        let tradedShares = try InvestmentShareHistory().sharesHeld(
            by: tradePortfolio,
            in: stock,
            before: exDate,
            in: context
        )

        XCTAssertEqual(openingShares, 20)
        XCTAssertEqual(tradedShares, 20)
        XCTAssertEqual((openingHolding.quantity ?? .zero).decimalValue, 10)
    }

    func testOpeningPositionIsNotInflatedByPurchaseAfterExDate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)
        let openingDate = utcDate(year: 2026, month: 12, day: 1)
        let exDate = utcDate(year: 2026, month: 12, day: 10)

        let holding = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 100,
            averageCostPerShareGBP: 5,
            openingBalanceAsOf: openingDate
        )
        _ = makeTrade(
            in: context,
            portfolio: portfolio,
            stock: stock,
            type: .buy,
            quantity: 50,
            executedAt: utcDate(year: 2026, month: 12, day: 12, hour: 10)
        )
        // Simulate the current holding total after the later purchase.
        holding.quantity = 150

        let shares = try InvestmentShareHistory().sharesHeld(
            by: portfolio,
            in: stock,
            before: exDate,
            in: context
        )

        XCTAssertEqual(shares, 100)
    }

    func testOpeningPositionAndEarlierTradesAreReplayedTogether() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)
        let openingDate = utcDate(year: 2026, month: 12, day: 1)
        let exDate = utcDate(year: 2026, month: 12, day: 10)

        _ = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 100,
            averageCostPerShareGBP: 5,
            openingBalanceAsOf: openingDate
        )
        _ = makeTrade(
            in: context,
            portfolio: portfolio,
            stock: stock,
            type: .buy,
            quantity: 50,
            executedAt: utcDate(year: 2026, month: 12, day: 5, hour: 10)
        )

        let shares = try InvestmentShareHistory().sharesHeld(
            by: portfolio,
            in: stock,
            before: exDate,
            in: context
        )

        XCTAssertEqual(shares, 150)
    }

    func testUsesDividendTaxRateConfiguredForPaymentTaxYear() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)
        let exDate = utcDate(year: 2026, month: 12, day: 10)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 100,
            executedAt: utcDate(year: 2026, month: 12, day: 1, hour: 10)
        )

        let rulesRequest: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
        rulesRequest.predicate = NSPredicate(format: "taxYear == %@", "2026/27")
        let rules = try XCTUnwrap(context.fetch(rulesRequest).first)
        rules.dividendTaxRate = NSDecimalNumber(string: "0.10")
        rules.dividendAllowanceGBP = NSDecimalNumber.zero

        let event = makeDividendEvent(in: context, stock: stock, exDate: exDate)
        makeRate(
            in: context,
            date: utcDate(year: 2027, month: 1, day: 8),
            base: "USD",
            quote: "GBP",
            value: "1"
        )

        let result = try DividendCalculationService().calculate(
            event: event,
            for: portfolio,
            in: context
        )

        XCTAssertEqual(result.grossAmountGBP, Decimal(string: "42")!)
        XCTAssertEqual(result.estimatedDividendTaxGBP, Decimal(string: "4.2")!)
    }

    func testDividendAllowanceIsSharedAcrossPortfoliosForTheTaxYear() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let firstPortfolio = makePortfolio(in: context)
        let secondPortfolio = makePortfolio(in: context, name: "Second Portfolio")
        let stock = makeStock(in: context)
        let exDate = utcDate(year: 2026, month: 12, day: 10)

        _ = makeTrade(
            in: context, portfolio: secondPortfolio, stock: stock,
            type: .buy, quantity: 100,
            executedAt: utcDate(year: 2026, month: 12, day: 1, hour: 10)
        )

        let rulesRequest: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
        rulesRequest.predicate = NSPredicate(format: "taxYear == %@", "2026/27")
        let rules = try XCTUnwrap(context.fetch(rulesRequest).first)
        rules.dividendTaxRate = NSDecimalNumber(string: "0.10")
        rules.dividendAllowanceGBP = NSDecimalNumber(value: 500)

        _ = DividendRecord(
            context: context,
            portfolio: firstPortfolio,
            stock: stock,
            dividendEventID: UUID(),
            sharesHeld: 1,
            grossAmountGBP: 480,
            paymentDate: utcDate(year: 2026, month: 12, day: 20)
        )

        let event = makeDividendEvent(in: context, stock: stock, exDate: exDate)
        makeRate(
            in: context,
            date: utcDate(year: 2027, month: 1, day: 8),
            base: "USD",
            quote: "GBP",
            value: "1"
        )

        let result = try DividendCalculationService().calculate(
            event: event,
            for: secondPortfolio,
            in: context
        )

        XCTAssertEqual(result.grossAmountGBP, Decimal(string: "42")!)
        XCTAssertEqual(result.taxableDividendAmountGBP, Decimal(22))
        XCTAssertEqual(result.estimatedDividendTaxGBP, Decimal(string: "2.2")!)
    }

    func testCalculatesEntitlementFromTradesBeforeExDate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)
        let exDate = utcDate(year: 2026, month: 12, day: 10)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 100,
            executedAt: utcDate(year: 2026, month: 12, day: 1, hour: 10)
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 20,
            executedAt: utcDate(year: 2026, month: 12, day: 5, hour: 10)
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 50,
            executedAt: utcDate(year: 2026, month: 12, day: 8, hour: 10)
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 30,
            executedAt: utcDate(year: 2026, month: 12, day: 10, hour: 9)
        )

        let event = makeDividendEvent(in: context, stock: stock, exDate: exDate)
        makeRate(
            in: context,
            date: utcDate(year: 2027, month: 1, day: 5),
            base: "USD",
            quote: "GBP",
            value: "1.25"
        )
        makeRate(
            in: context,
            date: utcDate(year: 2027, month: 1, day: 9),
            base: "USD",
            quote: "GBP",
            value: "2.00"
        )
        let rulesRequest: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
        rulesRequest.predicate = NSPredicate(format: "taxYear == %@", "2026/27")
        try XCTUnwrap(context.fetch(rulesRequest).first).dividendAllowanceGBP = .zero

        let result = try DividendCalculationService().calculate(
            event: event,
            for: portfolio,
            withholdingTaxRate: Decimal(string: "0.10")!,
            estimatedDividendTaxRate: Decimal(string: "0.05")!,
            in: context
        )

        XCTAssertEqual(result.sharesHeld, 130)
        XCTAssertEqual(result.grossAmount, Decimal(string: "54.6")!)
        XCTAssertEqual(result.grossAmountGBP, Decimal(string: "68.25")!)
        XCTAssertEqual(result.withholdingTaxGBP, Decimal(string: "6.825")!)
        XCTAssertEqual(result.estimatedDividendTaxGBP, Decimal(string: "3.4125")!)
        XCTAssertEqual(result.netAmountGBP, Decimal(string: "58.0125")!)
    }

    func testIgnoresTradesForOtherPortfoliosAndCancelledTrades() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let otherPortfolio = makePortfolio(in: context, name: "Other")
        let stock = makeStock(in: context)
        let exDate = utcDate(year: 2026, month: 12, day: 10)

        _ = makeTrade(
            in: context, portfolio: otherPortfolio, stock: stock,
            type: .buy, quantity: 500,
            executedAt: utcDate(year: 2026, month: 12, day: 1, hour: 10)
        )
        let cancelled = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 200,
            executedAt: utcDate(year: 2026, month: 12, day: 2, hour: 10)
        )
        cancelled.status = .cancelled

        let event = makeDividendEvent(in: context, stock: stock, exDate: exDate)
        makeRate(
            in: context,
            date: utcDate(year: 2027, month: 1, day: 8),
            base: "USD",
            quote: "GBP",
            value: "1"
        )
        let result = try DividendCalculationService().calculate(
            event: event,
            for: portfolio,
            in: context
        )

        XCTAssertEqual(result.sharesHeld, .zero)
        XCTAssertEqual(result.netAmountGBP, .zero)
    }

    func testUsesExDateWhenPaymentDateIsUnavailable() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)
        let exDate = utcDate(year: 2026, month: 12, day: 10)
        let event = makeDividendEvent(in: context, stock: stock, exDate: exDate)
        event.paymentDate = nil

        makeRate(
            in: context,
            date: exDate,
            base: "USD",
            quote: "GBP",
            value: "0.80"
        )

        let result = try DividendCalculationService().calculate(
            event: event,
            for: portfolio,
            in: context
        )

        XCTAssertEqual(result.exchangeRateToGBP, Decimal(string: "0.80")!)
    }

    func testRejectsNegativeShareBalance() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)
        let exDate = utcDate(year: 2026, month: 12, day: 10)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 10,
            executedAt: utcDate(year: 2026, month: 12, day: 1, hour: 10)
        )

        let event = makeDividendEvent(in: context, stock: stock, exDate: exDate)
        makeRate(
            in: context,
            date: utcDate(year: 2027, month: 1, day: 8),
            base: "USD",
            quote: "GBP",
            value: "1"
        )

        XCTAssertThrowsError(
            try DividendCalculationService().calculate(
                event: event,
                for: portfolio,
                in: context
            )
        ) { error in
            XCTAssertEqual(
                error as? DividendCalculationError,
                .invalidTradeQuantity
            )
        }
    }

    func testRejectsUnknownTradeTypeInsteadOfTreatingItAsBuy() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)
        let exDate = utcDate(year: 2026, month: 12, day: 10)

        let trade = makeTrade(
            in: context,
            portfolio: portfolio,
            stock: stock,
            type: .buy,
            quantity: 10,
            executedAt: utcDate(year: 2026, month: 12, day: 1, hour: 10)
        )
        trade.tradeTypeRawValue = "unknown"

        let event = makeDividendEvent(in: context, stock: stock, exDate: exDate)
        makeRate(
            in: context,
            date: utcDate(year: 2027, month: 1, day: 8),
            base: "USD",
            quote: "GBP",
            value: "1"
        )

        XCTAssertThrowsError(
            try DividendCalculationService().calculate(
                event: event,
                for: portfolio,
                in: context
            )
        ) { error in
            XCTAssertEqual(
                error as? DividendCalculationError,
                .invalidTradeHistory
            )
        }
    }

    func testRejectsCombinedTaxRatesAboveOne() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)
        let event = makeDividendEvent(
            in: context,
            stock: stock,
            exDate: utcDate(year: 2026, month: 12, day: 10)
        )

        XCTAssertThrowsError(
            try DividendCalculationService().calculate(
                event: event,
                for: portfolio,
                withholdingTaxRate: Decimal(string: "0.7")!,
                estimatedDividendTaxRate: Decimal(string: "0.4")!,
                in: context
            )
        ) { error in
            XCTAssertEqual(
                error as? DividendCalculationError,
                .combinedTaxRatesExceedOne
            )
        }
    }

    private func makePortfolio(
        in context: NSManagedObjectContext,
        name: String = "Test Portfolio"
    ) -> Portfolio {
        Portfolio(context: context, name: name)
    }

    private func makeStock(in context: NSManagedObjectContext) -> Stock {
        Stock(
            context: context,
            symbol: "VOD",
            companyName: "Vodafone Group",
            exchangeCode: "LSE",
            countryCode: "GB",
            currencyCode: "USD"
        )
    }

    private func makeDividendEvent(
        in context: NSManagedObjectContext,
        stock: Stock,
        exDate: Date
    ) -> MarketDividendEvent {
        MarketDividendEvent(
            context: context,
            stock: stock,
            exDate: exDate,
            amountPerShare: Decimal(string: "0.42")!,
            currencyCode: "USD",
            paymentDate: utcDate(year: 2027, month: 1, day: 8),
            sourceIdentifier: "test-provider"
        )
    }

    @discardableResult
    private func makeTrade(
        in context: NSManagedObjectContext,
        portfolio: Portfolio,
        stock: Stock,
        type: TradeType,
        quantity: Decimal,
        executedAt: Date
    ) -> TradeTransaction {
        TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: type,
            quantity: quantity,
            pricePerShare: 10,
            tradeCurrencyCode: "USD",
            exchangeRateToGBP: 1,
            executedAt: executedAt
        )
    }


    private func makeRate(
        in context: NSManagedObjectContext,
        date: Date,
        base: String,
        quote: String,
        value: String
    ) {
        _ = ExchangeRate(
            context: context,
            rateDate: date,
            baseCurrencyCode: base,
            quoteCurrencyCode: quote,
            rate: Decimal(string: value)!,
            sourceIdentifier: "test-provider"
        )
    }

    private func utcDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int = 0
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour
        ))!
    }
}
