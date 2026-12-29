import Foundation
import XCTest
import CoreData
@testable import Stockypoo

@MainActor
final class CashAcquisitionServiceTests: XCTestCase {
    func testClosesEveryPortfolioAtTheOfferPrice() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let first = makeHolder(of: stock, quantity: 100, in: context)
        let second = makeHolder(of: stock, quantity: 40, in: context)
        let closed = try CashAcquisitionService().apply(to: stock, pricePerShare: 235,
            exchangeRateToGBP: Decimal(1) / 100, effectiveDate: date(month: 11, day: 30), in: context)
        XCTAssertEqual(closed, 2)
        XCTAssertFalse(stock.isActive)
        for portfolio in [first, second] {
            let history = try RealisedGainLossService().calculate(for: portfolio, stock: stock, in: context)
            XCTAssertEqual(history.endingQuantity, 0)
        }
    }
    func testAFailureLeavesEveryHoldingUntouched() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let first = makeHolder(of: stock, quantity: 100, in: context)
        _ = makeHolder(of: stock, quantity: 40, day: 2, month: 12, in: context)
        XCTAssertThrowsError(try CashAcquisitionService().apply(to: stock, pricePerShare: 235,
            exchangeRateToGBP: Decimal(1) / 100, effectiveDate: date(month: 11, day: 30), in: context))
        let history = try RealisedGainLossService().calculate(for: first, stock: stock, in: context)
        XCTAssertEqual(history.endingQuantity, 100)
        XCTAssertTrue(stock.isActive)
        XCTAssertFalse(context.hasChanges)
    }
    private func makeStock(in context: NSManagedObjectContext) -> Stock {
        Stock(context: context, symbol: "ELCO", companyName: "Eleco plc",
              exchangeCode: "LSE", countryCode: "GB", currencyCode: "GBX")
    }
    private func makeHolder(of stock: Stock, quantity: Decimal, day: Int = 1,
                            month: Int = 10, in context: NSManagedObjectContext) -> Portfolio {
        let portfolio = Portfolio(context: context, name: "Portfolio \(quantity)")
        portfolio.startDate = date(month: 1, day: 1)
        _ = TradeTransaction(context: context, portfolio: portfolio, stock: stock, tradeType: .buy,
            quantity: quantity, pricePerShare: 100, tradeCurrencyCode: "GBX",
            exchangeRateToGBP: Decimal(1) / 100, banditFeeGBP: 0,
            executedAt: date(month: month, day: day))
        return portfolio
    }
    private func date(month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 10))!
    }
}