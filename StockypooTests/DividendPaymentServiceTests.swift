import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class DividendPaymentServiceTests: XCTestCase {

    func testCreditsNetDividendAndCreatesLinkedRecords() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Test", startingCapitalGBP: 1_000)
        let stock = makeStock(in: context)
        let calculation = makeCalculation(portfolio: portfolio, stock: stock)

        let result = try DividendPaymentService().process(
            calculation,
            for: portfolio,
            stock: stock,
            processingDate: utcDate(year: 2027, month: 1, day: 10),
            in: context
        )

        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, Decimal(string: "1058.0125")!)
        XCTAssertEqual((result.dividendRecord.netAmountGBP ?? .zero).decimalValue, Decimal(string: "58.0125")!)
        XCTAssertEqual(result.dividendRecord.dividendEventID, calculation.dividendEventID)
        XCTAssertEqual(result.taxTransaction.eventType, .dividend)
        XCTAssertEqual((result.taxTransaction.taxableAmountGBP ?? .zero).decimalValue, Decimal(string: "68.25")!)
        XCTAssertEqual((result.taxTransaction.estimatedTaxGBP ?? .zero).decimalValue, Decimal(string: "3.4125")!)
        XCTAssertEqual(result.taxTransaction.dividendRecordID, result.dividendRecord.id)
        XCTAssertEqual(result.taxTransaction.taxYear, "2026/27")
    }

    func testPreventsProcessingSameDividendTwice() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Test", startingCapitalGBP: 1_000)
        let stock = makeStock(in: context)
        let calculation = makeCalculation(portfolio: portfolio, stock: stock)
        let service = DividendPaymentService()

        _ = try service.process(
            calculation,
            for: portfolio,
            stock: stock,
            processingDate: utcDate(year: 2027, month: 1, day: 10),
            in: context
        )

        XCTAssertThrowsError(
            try service.process(
                calculation,
                for: portfolio,
                stock: stock,
                processingDate: utcDate(year: 2027, month: 1, day: 10),
                in: context
            )
        ) { error in
            XCTAssertEqual(error as? DividendPaymentError, .alreadyProcessed)
        }

        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, Decimal(string: "1058.0125")!)
    }

    func testDoesNotProcessBeforePaymentDate() {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Test", startingCapitalGBP: 1_000)
        let stock = makeStock(in: context)
        let calculation = makeCalculation(portfolio: portfolio, stock: stock)

        XCTAssertThrowsError(
            try DividendPaymentService().process(
                calculation,
                for: portfolio,
                stock: stock,
                processingDate: utcDate(year: 2027, month: 1, day: 7),
                in: context
            )
        ) { error in
            XCTAssertEqual(error as? DividendPaymentError, .paymentDateNotReached)
        }

        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, 1_000)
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

    private func makeCalculation(
        portfolio: Portfolio,
        stock: Stock
    ) -> DividendCalculation {
        DividendCalculation(
            portfolioID: portfolio.id!,
            stockID: stock.id!,
            dividendEventID: UUID(),
            exDate: utcDate(year: 2026, month: 12, day: 10),
            paymentDate: utcDate(year: 2027, month: 1, day: 8),
            currencyCode: "USD",
            amountPerShare: Decimal(string: "0.42")!,
            sharesHeld: 130,
            grossAmount: Decimal(string: "54.6")!,
            exchangeRateToGBP: Decimal(string: "1.25")!,
            grossAmountGBP: Decimal(string: "68.25")!,
            withholdingTaxGBP: Decimal(string: "6.825")!,
            taxableDividendAmountGBP: Decimal(string: "68.25")!,
            estimatedDividendTaxGBP: Decimal(string: "3.4125")!,
            netAmountGBP: Decimal(string: "58.0125")!
        )
    }

    private func utcDate(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}
