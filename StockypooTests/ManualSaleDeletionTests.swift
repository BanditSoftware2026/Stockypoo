import XCTest
import CoreData
@testable import Stockypoo

@MainActor
final class ManualSaleDeletionTests: XCTestCase {
    func testDeletingASaleRestoresSharesCashAndTax() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let (portfolio, stock) = try makePosition(in: context)
        let cashBefore = try cash(of: portfolio, in: context)
        let sale = try sell(stock, from: portfolio, in: context)

        _ = try await ManualCorporateActionDeletionService().deleteSale(sale, in: context)

        let history = try RealisedGainLossService().calculate(for: portfolio, stock: stock, in: context)
        XCTAssertEqual(history.endingQuantity, 100)
        XCTAssertEqual(try cash(of: portfolio, in: context), cashBefore)
        let tax: NSFetchRequest<TaxTransaction> = TaxTransaction.fetchRequest()
        XCTAssertEqual(try context.count(for: tax), 0)
    }

    func testASaleThatFundedALaterPurchaseIsKept() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let (portfolio, stock) = try makePosition(in: context)
        let sale = try sell(stock, from: portfolio, in: context)
        // Spends almost all the cash, including the sale proceeds.
        _ = try InvestmentPurchaseService(banditFeeRate: .zero).purchase(
            stock: stock, for: portfolio, quantity: 950, pricePerShare: 10,
            exchangeRateToGBP: 1, marketPriceAsOf: date(month: 3),
            executedAt: date(month: 3), in: context)

        do {
            _ = try await ManualCorporateActionDeletionService().deleteSale(sale, in: context)
            XCTFail("Expected the deletion to be refused")
        } catch {
            XCTAssertEqual(error as? ManualCorporateActionDeletionError, .saleProceedsSpent)
        }
        XCTAssertFalse(sale.isDeleted)
        XCTAssertFalse(context.hasChanges)
    }

    /// 10,000 starting capital, then 100 shares bought at 10.
    private func makePosition(in context: NSManagedObjectContext) throws -> (Portfolio, Stock) {
        let stock = Stock(context: context, symbol: "ELCO", companyName: "Eleco plc",
                          exchangeCode: "LSE", countryCode: "GB", currencyCode: "GBP")
        let portfolio = Portfolio(context: context, name: "Test",
                                  startingCapitalGBP: 10_000, startDate: date(month: 1))
        _ = try InvestmentPurchaseService(banditFeeRate: .zero).purchase(
            stock: stock, for: portfolio, quantity: 100, pricePerShare: 10,
            exchangeRateToGBP: 1, marketPriceAsOf: date(month: 1),
            executedAt: date(month: 1), in: context)
        return (portfolio, stock)
    }

    private func sell(_ stock: Stock, from portfolio: Portfolio,
                      in context: NSManagedObjectContext) throws -> TradeTransaction {
        try InvestmentSaleService(banditFeeRate: .zero).sell(
            stock: stock, from: portfolio, quantity: 50, pricePerShare: 12,
            exchangeRateToGBP: 1, marketPriceAsOf: date(month: 2),
            executedAt: date(month: 2), in: context).transaction
    }

    private func cash(of portfolio: Portfolio, in context: NSManagedObjectContext) throws -> Decimal {
        try PortfolioCashHistoryService().currentCashBalance(for: portfolio, in: context)
    }

    private func date(month: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: 2026, month: month, day: 10, hour: 10))!
    }
}
