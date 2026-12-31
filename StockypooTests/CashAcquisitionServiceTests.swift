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

    func testDeletingAnAcquisitionReopensEveryPortfolio() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let first = makeHolder(of: stock, quantity: 100, in: context)
        let second = makeHolder(of: stock, quantity: 40, in: context)
        try CashAcquisitionService().apply(to: stock, pricePerShare: 235,
            exchangeRateToGBP: Decimal(1) / 100, effectiveDate: date(month: 11, day: 30), in: context)

        _ = try await ManualCorporateActionDeletionService()
            .deleteCashAcquisition(containing: try sale(of: first, in: context), in: context)

        XCTAssertTrue(stock.isActive)
        let tax: NSFetchRequest<TaxTransaction> = TaxTransaction.fetchRequest()
        XCTAssertEqual(try context.count(for: tax), 0)
        for (portfolio, quantity) in [(first, Decimal(100)), (second, Decimal(40))] {
            let history = try RealisedGainLossService().calculate(for: portfolio, stock: stock, in: context)
            XCTAssertEqual(history.endingQuantity, quantity)
        }
    }


    func testAnAcquisitionInAnArchivedPortfolioIsKept() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let first = makeHolder(of: stock, quantity: 100, in: context)
        let second = makeHolder(of: stock, quantity: 40, in: context)
        try CashAcquisitionService().apply(to: stock, pricePerShare: 235,
            exchangeRateToGBP: Decimal(1) / 100, effectiveDate: date(month: 11, day: 30), in: context)
        second.isArchived = true

        await assertDeletionRefused(of: try sale(of: first, in: context), with: .archivedPortfolio, in: context)
        XCTAssertFalse(stock.isActive)
    }

    func testAnAcquisitionThatFundedALaterPurchaseIsKept() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let portfolio = makeHolder(of: stock, quantity: 100, in: context)
        // The opening holding was funded by the portfolio's original capital.
        // This leaves the full £235 acquisition proceeds available for the later purchase.
        portfolio.startingCapitalGBP = 100
        portfolio.cashBalanceGBP = 100
        try CashAcquisitionService().apply(to: stock, pricePerShare: 235,
            exchangeRateToGBP: Decimal(1) / 100, effectiveDate: date(month: 11, day: 30), in: context)
        let other = Stock(context: context, symbol: "OTHR", companyName: "Other plc",
                          exchangeCode: "LSE", countryCode: "GB", currencyCode: "GBP")
        // Affordable only with the acquisition proceeds.
        _ = try InvestmentPurchaseService(banditFeeRate: .zero).purchase(
            stock: other, for: portfolio, quantity: 2, pricePerShare: 100,
            exchangeRateToGBP: 1, marketPriceAsOf: date(month: 12, day: 1),
            executedAt: date(month: 12, day: 1), in: context)

        await assertDeletionRefused(of: try sale(of: portfolio, in: context), with: .saleProceedsSpent, in: context)
        XCTAssertFalse(stock.isActive)
    }

    private func assertDeletionRefused(of sale: TradeTransaction,
                                       with expected: ManualCorporateActionDeletionError,
                                       in context: NSManagedObjectContext) async {
        do {
            _ = try await ManualCorporateActionDeletionService()
                .deleteCashAcquisition(containing: sale, in: context)
            XCTFail("Expected the deletion to be refused")
        } catch {
            XCTAssertEqual(error as? ManualCorporateActionDeletionError, expected)
        }
    }

    func testAnOrdinarySaleCannotBeDeleted() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let portfolio = makeHolder(of: stock, quantity: 100, in: context)
        _ = try InvestmentSaleService(banditFeeRate: .zero).sell(stock: stock, from: portfolio,
            quantity: 10, pricePerShare: 235, exchangeRateToGBP: Decimal(1) / 100,
            marketPriceAsOf: date(month: 11, day: 30), executedAt: date(month: 11, day: 30), in: context)
        do {
            _ = try await ManualCorporateActionDeletionService()
                .deleteCashAcquisition(containing: try sale(of: portfolio, in: context), in: context)
            XCTFail("Expected the deletion to be refused")
        } catch {
            XCTAssertEqual(error as? ManualCorporateActionDeletionError, .notManualEntry)
        }
    }

    private func sale(of portfolio: Portfolio, in context: NSManagedObjectContext) throws -> TradeTransaction {
        let request: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
        request.predicate = NSPredicate(format: "portfolio == %@ AND tradeTypeRawValue == %@",
                                        portfolio, TradeType.sell.rawValue)
        return try XCTUnwrap(context.fetch(request).first)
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