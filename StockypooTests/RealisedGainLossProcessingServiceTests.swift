import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class RealisedGainLossProcessingServiceTests: XCTestCase {

    func testCreatesCapitalGainTaxRecordForEachSale() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Test", startingCapitalGBP: 1_000)
        portfolio.startDate = utcDate(day: 1).addingTimeInterval(-86_400)
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 100, price: 10, fee: 5, day: 1
        )
        let sale = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 50, price: 14, fee: 3.5, day: 2
        )

        let calculation = try RealisedGainLossService().calculate(
            for: portfolio, stock: stock, in: context
        )
        let originalCash = (portfolio.cashBalanceGBP ?? .zero).decimalValue

        let result = try RealisedGainLossProcessingService().process(
            calculation,
            for: portfolio,
            stock: stock,
            estimatedCapitalGainsTaxRate: Decimal(string: "0.20")!,
            annualExemptionGBP: .zero,
            taxRulesVersion: "simulation-test-v1",
            in: context
        )

        let record = try XCTUnwrap(result.taxTransactions.first)
        XCTAssertEqual(result.processedSaleCount, 1)
        XCTAssertEqual(record.eventType, .capitalGain)
        XCTAssertEqual((record.taxableAmountGBP ?? .zero).decimalValue, Decimal(string: "194")!)
        XCTAssertEqual((record.estimatedTaxGBP ?? .zero).decimalValue, Decimal(string: "38.8")!)
        XCTAssertEqual(record.relatedTransaction, sale)
        XCTAssertEqual(record.relatedTransactionID, sale.id)
        XCTAssertEqual(record.taxYear, "2026/27")
        XCTAssertEqual(record.taxRulesVersion, "simulation-test-v1")
        XCTAssertEqual(result.totalRealisedGainLossGBP, Decimal(string: "194")!)
        XCTAssertEqual(result.totalEstimatedTaxGBP, Decimal(string: "38.8")!)
        XCTAssertNotEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, originalCash)
        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, Decimal(string: "652.7")!)
        XCTAssertEqual((portfolio.taxPaidGBP ?? .zero).decimalValue, Decimal(string: "38.8")!)
        XCTAssertEqual(portfolio.availableCashGBP, Decimal(string: "652.7")!)
        XCTAssertEqual(
            try PortfolioCashHistoryService().availableCash(
                for: portfolio,
                asOf: utcDate(day: 3),
                in: context
            ),
            Decimal(string: "652.7")!
        )

        _ = try RealisedGainLossProcessingService().process(
            calculation,
            for: portfolio,
            stock: stock,
            estimatedCapitalGainsTaxRate: Decimal(string: "0.20")!,
            annualExemptionGBP: .zero,
            taxRulesVersion: "simulation-test-v1",
            in: context
        )
        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, Decimal(string: "652.7")!)

        _ = try RealisedGainLossProcessingService().process(
            calculation,
            for: portfolio,
            stock: stock,
            estimatedCapitalGainsTaxRate: Decimal(string: "0.10")!,
            annualExemptionGBP: .zero,
            taxRulesVersion: "simulation-test-v2",
            in: context
        )
        XCTAssertEqual((sale.capitalGainsTaxPaidGBP ?? .zero).decimalValue, Decimal(string: "19.4")!)
        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, Decimal(string: "672.1")!)
        XCTAssertEqual((portfolio.taxPaidGBP ?? .zero).decimalValue, Decimal(string: "19.4")!)
    }

    func testUsesCapitalGainsRateAndExemptionForSaleTaxYear() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Configured Rules")
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 10, fee: 0, day: 1
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 10, price: 20, fee: 0, day: 2
        )

        let rulesRequest: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
        rulesRequest.predicate = NSPredicate(format: "taxYear == %@", "2026/27")
        let rules = try XCTUnwrap(context.fetch(rulesRequest).first)
        rules.annualCGTExemptionGBP = NSDecimalNumber(value: 50)
        rules.capitalGainsTaxRate = NSDecimalNumber(string: "0.20")

        let calculation = try RealisedGainLossService().calculate(
            for: portfolio, stock: stock, in: context
        )
        let result = try RealisedGainLossProcessingService().process(
            calculation,
            for: portfolio,
            stock: stock,
            in: context
        )

        XCTAssertEqual(result.totalRealisedGainLossGBP, 100)
        XCTAssertEqual(result.totalEstimatedTaxGBP, 10)
    }

    func testRecordsLossAsNegativeAmountWithNoEstimatedTax() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Test")
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 100, fee: 5, day: 1
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 5, price: 90, fee: 2.25, day: 2
        )

        let calculation = try RealisedGainLossService().calculate(
            for: portfolio, stock: stock, in: context
        )
        let result = try RealisedGainLossProcessingService().process(
            calculation,
            for: portfolio,
            stock: stock,
            estimatedCapitalGainsTaxRate: Decimal(string: "0.20")!,
            annualExemptionGBP: .zero,
            in: context
        )

        let record = try XCTUnwrap(result.taxTransactions.first)
        XCTAssertEqual((record.taxableAmountGBP ?? .zero).decimalValue, Decimal(string: "-54.75")!)
        XCTAssertEqual((record.estimatedTaxGBP ?? .zero).decimalValue, .zero)
    }

    func testReprocessingSaleRebuildsTaxRecordWithoutDuplicates() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Test")
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 10, fee: 0, day: 1
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 5, price: 12, fee: 0, day: 2
        )

        let calculation = try RealisedGainLossService().calculate(
            for: portfolio, stock: stock, in: context
        )
        let service = RealisedGainLossProcessingService()

        _ = try service.process(
            calculation,
            for: portfolio,
            stock: stock,
            estimatedCapitalGainsTaxRate: Decimal(string: "0.20")!,
            in: context
        )

        let recalculated = try service.process(
            calculation,
            for: portfolio,
            stock: stock,
            estimatedCapitalGainsTaxRate: Decimal(string: "0.20")!,
            annualExemptionGBP: .zero,
            in: context
        )
        XCTAssertEqual(recalculated.processedSaleCount, 1)

        let taxRequest: NSFetchRequest<TaxTransaction> = TaxTransaction.fetchRequest()
        taxRequest.predicate = NSPredicate(format: "portfolio == %@", portfolio)
        XCTAssertEqual(try context.count(for: taxRequest), 1)
    }

    func testRejectsInvalidTaxRateBeforeCreatingRecords() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Test")
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 10, fee: 0, day: 1
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 5, price: 12, fee: 0, day: 2
        )

        let calculation = try RealisedGainLossService().calculate(
            for: portfolio, stock: stock, in: context
        )

        XCTAssertThrowsError(
            try RealisedGainLossProcessingService().process(
                calculation,
                for: portfolio,
                stock: stock,
                estimatedCapitalGainsTaxRate: Decimal(string: "1.01")!,
                in: context
            )
        ) { error in
            XCTAssertEqual(error as? RealisedGainLossProcessingError, .invalidTaxRate)
        }

        let request: NSFetchRequest<TaxTransaction> = TaxTransaction.fetchRequest()
        XCTAssertEqual(try context.count(for: request), 0)
    }


    func testAnnualExemptionIsSharedAcrossPortfolios() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolioA = Portfolio(context: context, name: "Portfolio A")
        let portfolioB = Portfolio(context: context, name: "Portfolio B")
        let stock = makeStock(in: context)

        _ = makeTrade(in: context, portfolio: portfolioA, stock: stock,
                      type: .buy, quantity: 100, price: 10, fee: 0, day: 1)
        _ = makeTrade(in: context, portfolio: portfolioA, stock: stock,
                      type: .sell, quantity: 100, price: 50, fee: 0, day: 2)
        _ = makeTrade(in: context, portfolio: portfolioB, stock: stock,
                      type: .buy, quantity: 100, price: 10, fee: 0, day: 1)
        _ = makeTrade(in: context, portfolio: portfolioB, stock: stock,
                      type: .sell, quantity: 100, price: 40, fee: 0, day: 3)

        let calculation = try RealisedGainLossService().calculate(
            for: portfolioB, stock: stock, in: context
        )
        let result = try RealisedGainLossProcessingService().process(
            calculation,
            for: portfolioB,
            stock: stock,
            in: context
        )

        XCTAssertEqual(result.processedSaleCount, 2)
        XCTAssertEqual(result.totalRealisedGainLossGBP, 7_000)
        XCTAssertEqual(result.totalEstimatedTaxGBP, 960)

        let taxRequest: NSFetchRequest<TaxTransaction> = TaxTransaction.fetchRequest()
        let records = try context.fetch(taxRequest)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(
            (records.first(where: { $0.portfolio == portfolioA })?.estimatedTaxGBP ?? .zero).decimalValue,
            240
        )
        XCTAssertEqual(
            (records.first(where: { $0.portfolio == portfolioB })?.estimatedTaxGBP ?? .zero).decimalValue,
            720
        )
        XCTAssertEqual((portfolioA.taxPaidGBP ?? .zero).decimalValue, 240)
        XCTAssertEqual((portfolioB.taxPaidGBP ?? .zero).decimalValue, 720)
        XCTAssertEqual(
            (portfolioA.taxPaidGBP ?? .zero).decimalValue
                + (portfolioB.taxPaidGBP ?? .zero).decimalValue,
            960
        )
    }

    func testLaterLossRevisesSharedAnnualTaxLiability() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolioA = Portfolio(context: context, name: "Portfolio A")
        let portfolioB = Portfolio(context: context, name: "Portfolio B")
        let startDate = utcDate(day: 1).addingTimeInterval(-86_400)
        portfolioA.startDate = startDate
        portfolioB.startDate = startDate
        // Different stocks: share matching is per stock, so each portfolio keeps its own
        // cost basis and B's later sale is still a genuine loss.
        let stock = makeStock(in: context)
        let stockB = makeStock(in: context, symbol: "BT.A", companyName: "BT Group")

        _ = makeTrade(in: context, portfolio: portfolioA, stock: stock,
                      type: .buy, quantity: 100, price: 10, fee: 0, day: 1)
        _ = makeTrade(in: context, portfolio: portfolioA, stock: stock,
                      type: .sell, quantity: 100, price: 80, fee: 0, day: 2)
        _ = makeTrade(in: context, portfolio: portfolioB, stock: stockB,
                      type: .buy, quantity: 100, price: 50, fee: 0, day: 1)
        _ = makeTrade(in: context, portfolio: portfolioB, stock: stockB,
                      type: .sell, quantity: 100, price: 30, fee: 0, day: 3)

        let calculation = try RealisedGainLossService().calculate(
            for: portfolioB, stock: stockB, in: context
        )
        let result = try RealisedGainLossProcessingService().process(
            calculation,
            for: portfolioB,
            stock: stockB,
            in: context
        )

        XCTAssertEqual(result.totalRealisedGainLossGBP, 5_000)
        XCTAssertEqual(result.totalEstimatedTaxGBP, 480)

        let taxRequest: NSFetchRequest<TaxTransaction> = TaxTransaction.fetchRequest()
        let records = try context.fetch(taxRequest)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(
            records.reduce(Decimal.zero) { $0 + ($1.estimatedTaxGBP ?? .zero).decimalValue },
            480
        )
        XCTAssertEqual(
            (records.first(where: { $0.portfolio == portfolioA })?.estimatedTaxGBP ?? .zero).decimalValue,
            960
        )
        XCTAssertEqual(
            (records.first(where: { $0.portfolio == portfolioB })?.estimatedTaxGBP ?? .zero).decimalValue,
            -480
        )
        XCTAssertEqual(
            (portfolioA.taxPaidGBP ?? .zero).decimalValue
                + (portfolioB.taxPaidGBP ?? .zero).decimalValue,
            480
        )
        XCTAssertEqual((portfolioA.cashBalanceGBP ?? .zero).decimalValue, 106_040)
        XCTAssertEqual((portfolioB.cashBalanceGBP ?? .zero).decimalValue, 98_480)
    }

    func testSameStockInTwoPortfoliosSharesOnePooledCostBasis() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let portfolioA = Portfolio(context: context, name: "Portfolio A")
        let portfolioB = Portfolio(context: context, name: "Portfolio B")
        let startDate = utcDate(day: 1).addingTimeInterval(-86_400)
        portfolioA.startDate = startDate
        portfolioB.startDate = startDate
        let stock = makeStock(in: context)

        // Pool after day 1: 200 shares costing 1,000 + 5,000, so £30 a share across both.
        _ = makeTrade(in: context, portfolio: portfolioA, stock: stock,
                      type: .buy, quantity: 100, price: 10, fee: 0, day: 1)
        _ = makeTrade(in: context, portfolio: portfolioA, stock: stock,
                      type: .sell, quantity: 100, price: 80, fee: 0, day: 2)
        _ = makeTrade(in: context, portfolio: portfolioB, stock: stock,
                      type: .buy, quantity: 100, price: 50, fee: 0, day: 1)
        _ = makeTrade(in: context, portfolio: portfolioB, stock: stock,
                      type: .sell, quantity: 100, price: 30, fee: 0, day: 3)

        let calculation = try RealisedGainLossService().calculate(
            for: portfolioB, stock: stock, in: context
        )
        let result = try RealisedGainLossProcessingService().process(
            calculation,
            for: portfolioB,
            stock: stock,
            in: context
        )

        // Totals are unchanged: 8,000 - 3,000 cost, then 3,000 - 3,000 cost.
        XCTAssertEqual(result.totalRealisedGainLossGBP, 5_000)
        XCTAssertEqual(result.totalEstimatedTaxGBP, 480)

        // But the gain lands on A's sale (cost £30 a share, not A's own £10), and B's
        // sale breaks even instead of being a loss.
        let records = try context.fetch(TaxTransaction.fetchRequest() as NSFetchRequest<TaxTransaction>)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(
            (records.first(where: { $0.portfolio == portfolioA })?.taxableAmountGBP ?? .zero).decimalValue,
            5_000
        )
        XCTAssertEqual(
            (records.first(where: { $0.portfolio == portfolioB })?.taxableAmountGBP ?? .zero).decimalValue,
            0
        )
        XCTAssertEqual(
            (records.first(where: { $0.portfolio == portfolioA })?.estimatedTaxGBP ?? .zero).decimalValue,
            480
        )
        XCTAssertEqual(
            (records.first(where: { $0.portfolio == portfolioB })?.estimatedTaxGBP ?? .zero).decimalValue,
            0
        )
        XCTAssertEqual((portfolioA.cashBalanceGBP ?? .zero).decimalValue, 106_520)
        XCTAssertEqual((portfolioB.cashBalanceGBP ?? .zero).decimalValue, 98_000)
    }

    private func makeStock(
        in context: NSManagedObjectContext,
        symbol: String = "VOD",
        companyName: String = "Vodafone Group"
    ) -> Stock {
        Stock(
            context: context,
            symbol: symbol,
            companyName: companyName,
            exchangeCode: "LSE",
            countryCode: "GB",
            currencyCode: "GBP"
        )
    }

    @discardableResult
    private func makeTrade(
        in context: NSManagedObjectContext,
        portfolio: Portfolio,
        stock: Stock,
        type: TradeType,
        quantity: Decimal,
        price: Decimal,
        fee: Decimal,
        day: Int
    ) -> TradeTransaction {
        TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: type,
            quantity: quantity,
            pricePerShare: price,
            tradeCurrencyCode: "GBP",
            exchangeRateToGBP: 1,
            banditFeeGBP: fee,
            executedAt: utcDate(day: day)
        )
    }

    private func utcDate(day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(
            year: 2026, month: 12, day: day, hour: 10
        ))!
    }
}
