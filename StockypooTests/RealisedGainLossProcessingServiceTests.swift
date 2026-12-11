import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class RealisedGainLossProcessingServiceTests: XCTestCase {

    func testCreatesCapitalGainTaxRecordForEachSale() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Test", startingCapitalGBP: 1_000)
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
        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, originalCash)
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
            in: context
        )

        let record = try XCTUnwrap(result.taxTransactions.first)
        XCTAssertEqual((record.taxableAmountGBP ?? .zero).decimalValue, Decimal(string: "-54.75")!)
        XCTAssertEqual((record.estimatedTaxGBP ?? .zero).decimalValue, .zero)
    }

    func testPreventsProcessingSameSaleTwice() throws {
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

        XCTAssertThrowsError(
            try service.process(
                calculation,
                for: portfolio,
                stock: stock,
                estimatedCapitalGainsTaxRate: Decimal(string: "0.20")!,
                in: context
            )
        ) { error in
            guard let processingError = error as? RealisedGainLossProcessingError,
                  case .alreadyProcessed = processingError else {
                return XCTFail("Expected alreadyProcessed, got \(error)")
            }
        }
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

        let request = NSFetchRequest<TaxTransaction>(entityName: "TaxTransaction")
        XCTAssertEqual(try context.count(for: request), 0)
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
