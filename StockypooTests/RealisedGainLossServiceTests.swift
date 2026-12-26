import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class RealisedGainLossServiceTests: XCTestCase {

    func testBackdatedPurchaseReplaysLaterSalesAndUpdatesHoldingProjection() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = utcDate(day: 1)
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 10, fee: 0, day: 1
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 8, price: 15, fee: 0, day: 3
        )

        let result = try InvestmentPurchaseService(banditFeeRate: Decimal(string: "0.005")!).purchase(
            stock: stock,
            for: portfolio,
            quantity: 5,
            pricePerShare: 12,
            exchangeRateToGBP: 1,
            marketPriceAsOf: utcDate(day: 2),
            executedAt: utcDate(day: 2),
            in: context
        )

        XCTAssertEqual(
            result.transaction.executedAt,
            UTCDateBoundary.localCalendarDayAsUTC(for: utcDate(day: 2))
        )
        XCTAssertEqual((result.holding.quantity ?? .zero).decimalValue, 7)
        XCTAssertEqual(
            (portfolio.cashBalanceGBP ?? .zero).decimalValue,
            Decimal(string: "99959.7")!
        )
        XCTAssertEqual(result.banditFeeGBP, Decimal(string: "0.3")!)

        let history = try RealisedGainLossService().calculate(
            for: portfolio,
            stock: stock,
            in: context
        )
        XCTAssertEqual(history.endingQuantity, 7)

        let sale = try XCTUnwrap(history.sales.first)
        let taxRequest: NSFetchRequest<TaxTransaction> = TaxTransaction.fetchRequest()
        taxRequest.predicate = NSPredicate(format: "portfolio == %@", portfolio)
        let taxRecords = try context.fetch(taxRequest)
        XCTAssertEqual(taxRecords.count, 1)
        XCTAssertEqual(
            (taxRecords[0].taxableAmountGBP ?? .zero).decimalValue,
            sale.realisedGainLossGBP
        )
        XCTAssertEqual(taxRecords[0].relatedTransaction?.id, sale.transactionID)
    }

    func testAppliesStockSplitBeforeCalculatingSaleCostBasis() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 10, fee: 0, day: 1
        )
        _ = StockSplitEvent(
            context: context,
            stock: stock,
            effectiveDate: utcDate(day: 2),
            numerator: 4,
            denominator: 1,
            sourceIdentifier: "test-provider"
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 10, price: 3, fee: 0, day: 3
        )

        let result = try RealisedGainLossService().calculate(
            for: portfolio,
            stock: stock,
            in: context
        )

        let sale = try XCTUnwrap(result.sales.first)
        XCTAssertEqual(sale.averageCostPerShareGBP, Decimal(string: "2.5")!)
        XCTAssertEqual(sale.costBasisDisposedGBP, 25)
        XCTAssertEqual(sale.realisedGainLossGBP, 5)
        XCTAssertEqual(sale.remainingQuantity, 30)
        XCTAssertEqual(sale.remainingCostBasisGBP, 75)
        XCTAssertEqual(result.endingQuantity, 30)
        XCTAssertEqual(result.endingCostBasisGBP, 75)
    }

    func testAsOfCalculationExcludesFutureTradesAndSplits() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 10, fee: 0, day: 1
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 5, price: 20, fee: 0, day: 12
        )
        _ = StockSplitEvent(
            context: context,
            stock: stock,
            effectiveDate: utcDate(day: 13),
            numerator: 2,
            denominator: 1,
            sourceIdentifier: "test-provider"
        )

        let result = try RealisedGainLossService().calculate(
            for: portfolio,
            stock: stock,
            asOf: utcDate(day: 10),
            in: context
        )

        XCTAssertEqual(result.endingQuantity, 10)
        XCTAssertEqual(result.endingCostBasisGBP, 100)
    }

    func testAsOfIncludesTradesAndSplitsLaterOnSameUTCDate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let tradeTime = calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 10, hour: 18
        ))!
        let splitTime = calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 10, hour: 19
        ))!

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
            executedAt: tradeTime
        )
        _ = StockSplitEvent(
            context: context,
            stock: stock,
            effectiveDate: splitTime,
            numerator: 2,
            denominator: 1,
            sourceIdentifier: "test-provider"
        )

        let result = try RealisedGainLossService().calculate(
            for: portfolio,
            stock: stock,
            asOf: utcDate(day: 10),
            in: context
        )

        XCTAssertEqual(result.endingQuantity, 20)
        XCTAssertEqual(result.endingCostBasisGBP, 100)
    }

    func testRealisedGainLossReplaysOpeningPositionWithLaterTrades() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)
        _ = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 100,
            averageCostPerShareGBP: 5,
            openingBalanceAsOf: utcDate(day: 1)
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 50, price: 20, fee: 0, day: 3
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 20, price: 18, fee: 0, day: 5
        )

        let result = try RealisedGainLossService().calculate(
            for: portfolio,
            stock: stock,
            in: context
        )

        XCTAssertEqual(result.endingQuantity, 130)
        XCTAssertEqual(result.endingCostBasisGBP, 1_300)
        XCTAssertEqual(result.sales.first?.costBasisDisposedGBP, 200)
    }

    func testHoldingProjectionRebuildsSplitAdjustedQuantityWithoutDoubleApplying() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)
        let holding = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 10,
            averageCostPerShareGBP: 10
        )
        holding.openingBalanceQuantityDecimal = .zero
        holding.openingBalanceCostBasisGBPDecimal = .zero

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 10, fee: 0, day: 1
        )
        _ = StockSplitEvent(
            context: context,
            stock: stock,
            effectiveDate: utcDate(day: 2),
            numerator: 4,
            denominator: 1,
            sourceIdentifier: "test-provider"
        )

        let projectionService = HoldingPositionProjectionService()
        XCTAssertEqual(try projectionService.synchronise(for: stock, in: context), 1)
        XCTAssertEqual((holding.quantity ?? .zero).decimalValue, 40)
        XCTAssertEqual((holding.totalCostBasisGBP ?? .zero).decimalValue, 100)
        XCTAssertEqual((holding.averageCostPerShareGBP ?? .zero).decimalValue, Decimal(string: "2.5")!)

        // Rebuilding the projection is idempotent: the same split is not applied twice.
        XCTAssertEqual(try projectionService.synchronise(for: stock, in: context), 1)
        XCTAssertEqual((holding.quantity ?? .zero).decimalValue, 40)
        XCTAssertEqual((holding.totalCostBasisGBP ?? .zero).decimalValue, 100)
    }

    func testSaleServiceUsesSplitAdjustedQuantityAndCostBasis() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = utcDate(day: 1)
        portfolio.startingCapitalGBP = 100
        portfolio.cashBalanceGBP = 100
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 10, fee: 0, day: 1
        )
        _ = StockSplitEvent(
            context: context,
            stock: stock,
            effectiveDate: utcDate(day: 2),
            numerator: 4,
            denominator: 1,
            sourceIdentifier: "test-provider"
        )

        let holding = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 40,
            averageCostPerShareGBP: Decimal(string: "2.5")!
        )
        holding.openingBalanceQuantityDecimal = .zero
        holding.openingBalanceCostBasisGBPDecimal = .zero

        let result = try InvestmentSaleService().sell(
            stock: stock,
            from: portfolio,
            quantity: 10,
            pricePerShare: 3,
            exchangeRateToGBP: 1,
            marketPriceAsOf: utcDate(day: 3),
            executedAt: utcDate(day: 3),
            in: context
        )

        XCTAssertEqual(result.transaction.tradeType, .sell)
        XCTAssertEqual((result.transaction.quantity ?? .zero).decimalValue, 10)
        XCTAssertEqual(result.banditFeeGBP, Decimal(string: "0.15")!)
        XCTAssertEqual(result.netProceedsGBP, Decimal(string: "29.85")!)
        XCTAssertEqual(result.realisedSale.averageCostPerShareGBP, Decimal(string: "2.5")!)
        XCTAssertEqual(result.realisedSale.costBasisDisposedGBP, 25)
        XCTAssertEqual(result.realisedSale.realisedGainLossGBP, Decimal(string: "4.85")!)
        XCTAssertEqual(result.remainingQuantity, 30)
        XCTAssertEqual(result.remainingCostBasisGBP, 75)
        XCTAssertEqual((holding.quantity ?? .zero).decimalValue, 30)
        XCTAssertEqual((holding.totalCostBasisGBP ?? .zero).decimalValue, 75)
        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, Decimal(string: "29.85")!)

        let bankRequest: NSFetchRequest<BanditBankEntry> = BanditBankEntry.fetchRequest()
        let bankEntries = try context.fetch(bankRequest)
        XCTAssertEqual(bankEntries.count, 1)
        XCTAssertEqual((bankEntries[0].feeAmountGBP ?? .zero).decimalValue, Decimal(string: "0.15")!)

        let taxRequest: NSFetchRequest<TaxTransaction> = TaxTransaction.fetchRequest()
        taxRequest.predicate = NSPredicate(format: "portfolio == %@", portfolio)
        let taxRecords = try context.fetch(taxRequest)
        XCTAssertEqual(taxRecords.count, 1)
        XCTAssertEqual(taxRecords[0].eventType, .capitalGain)
        XCTAssertEqual(
            (taxRecords[0].taxableAmountGBP ?? .zero).decimalValue,
            Decimal(string: "4.85")!
        )
        XCTAssertEqual((taxRecords[0].estimatedTaxGBP ?? .zero).decimalValue, .zero)
        XCTAssertEqual(taxRecords[0].relatedTransaction, result.transaction)
        XCTAssertEqual(taxRecords[0].taxYear, "2026/27")
        XCTAssertEqual((portfolio.taxPaidGBP ?? .zero).decimalValue, .zero)
    }

    func testSaleServiceRejectsSellingMoreThanSplitAdjustedHolding() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 10, fee: 0, day: 1
        )
        _ = StockSplitEvent(
            context: context,
            stock: stock,
            effectiveDate: utcDate(day: 2),
            numerator: 4,
            denominator: 1,
            sourceIdentifier: "test-provider"
        )

        XCTAssertThrowsError(
            try InvestmentSaleService().sell(
                stock: stock,
                from: portfolio,
                quantity: 41,
                pricePerShare: 3,
                exchangeRateToGBP: 1,
                marketPriceAsOf: utcDate(day: 3),
                executedAt: utcDate(day: 3),
                in: context
            )
        ) { error in
            guard let saleError = error as? InvestmentSaleError,
                  case .insufficientShares(let available, let requested) = saleError else {
                return XCTFail("Expected insufficientShares, got \(error)")
            }
            XCTAssertEqual(available, 40)
            XCTAssertEqual(requested, 41)
        }
    }

    func testCalculatesRealisedGainUsingWeightedAverageCostAndFees() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 100, price: 10, fee: Decimal(string: "5")!,
            day: 1
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 100, price: 20, fee: Decimal(string: "10")!,
            day: 2
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 50, price: 18, fee: Decimal(string: "4.5")!,
            day: 3
        )

        let result = try RealisedGainLossService().calculate(
            for: portfolio,
            stock: stock,
            in: context
        )

        let sale = try XCTUnwrap(result.sales.first)
        XCTAssertEqual(result.saleCount, 1)
        XCTAssertEqual(result.totalQuantitySold, 50)
        XCTAssertEqual(sale.averageCostPerShareGBP, Decimal(string: "15.075")!)
        XCTAssertEqual(sale.grossProceedsGBP, 900)
        XCTAssertEqual(sale.sellingFeeGBP, Decimal(string: "4.5")!)
        XCTAssertEqual(sale.netProceedsGBP, Decimal(string: "895.5")!)
        XCTAssertEqual(sale.costBasisDisposedGBP, Decimal(string: "753.75")!)
        XCTAssertEqual(sale.realisedGainLossGBP, Decimal(string: "141.75")!)
        XCTAssertEqual(sale.remainingQuantity, 150)
        XCTAssertEqual(sale.remainingCostBasisGBP, Decimal(string: "2261.25")!)
        XCTAssertEqual(result.totalRealisedGainLossGBP, Decimal(string: "141.75")!)
    }

    func testCalculatesRealisedLossAndIgnoresOtherPortfoliosAndCancelledTrades() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let otherPortfolio = makePortfolio(in: context, name: "Other")
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 100, fee: 5, day: 1
        )

        let cancelled = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 100, price: 1, fee: 0, day: 2
        )
        cancelled.status = .cancelled

        _ = makeTrade(
            in: context, portfolio: otherPortfolio, stock: stock,
            type: .buy, quantity: 100, price: 1, fee: 0, day: 2
        )

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 5, price: 90,
            fee: Decimal(string: "2.25")!, day: 3
        )

        let result = try RealisedGainLossService().calculate(
            for: portfolio,
            stock: stock,
            in: context
        )

        let sale = try XCTUnwrap(result.sales.first)
        XCTAssertEqual(sale.costBasisDisposedGBP, Decimal(string: "502.5")!)
        XCTAssertEqual(sale.netProceedsGBP, Decimal(string: "447.75")!)
        XCTAssertEqual(sale.realisedGainLossGBP, Decimal(string: "-54.75")!)
        XCTAssertEqual(sale.remainingQuantity, 5)
    }

    func testRejectsSaleOfMoreSharesThanHeld() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 5, price: 10, fee: 0, day: 1
        )
        let sale = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 6, price: 12, fee: 0, day: 2
        )

        XCTAssertThrowsError(
            try RealisedGainLossService().calculate(
                for: portfolio,
                stock: stock,
                in: context
            )
        ) { error in
            guard let realisedError = error as? RealisedGainLossError else {
                return XCTFail("Expected RealisedGainLossError, got \(error)")
            }
            guard case .insufficientShares(let transactionID, let available, let requested)
                    = realisedError else {
                return XCTFail("Expected insufficientShares, got \(realisedError)")
            }

            XCTAssertEqual(transactionID, sale.id)
            XCTAssertEqual(available, 5)
            XCTAssertEqual(requested, 6)
        }
    }

    func testReturnsZeroSummaryWhenThereAreNoSales() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 10, fee: 0, day: 1
        )

        let result = try RealisedGainLossService().calculate(
            for: portfolio,
            stock: stock,
            in: context
        )

        XCTAssertEqual(result.saleCount, 0)
        XCTAssertEqual(result.totalRealisedGainLossGBP, .zero)
        XCTAssertEqual(result.totalCostBasisDisposedGBP, .zero)
    }

    func testHistoricalPurchaseRejectsCashThatWasNotAvailableOnSelectedDate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = utcDate(day: 1)
        portfolio.startingCapitalGBP = 100
        portfolio.cashBalanceGBP = 100
        let stock = makeStock(in: context)

        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 9, price: 10, fee: 0, day: 1
        )
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 9, price: 10, fee: 0, day: 5
        )

        XCTAssertThrowsError(
            try InvestmentPurchaseService(banditFeeRate: 0).purchase(
                stock: stock,
                for: portfolio,
                quantity: 2,
                pricePerShare: 10,
                exchangeRateToGBP: 1,
                marketPriceAsOf: utcDate(day: 3),
                executedAt: utcDate(day: 3),
                in: context
            )
        ) { error in
            guard let purchaseError = error as? InvestmentPurchaseError,
                  case .insufficientCash(let required, let available) = purchaseError else {
                return XCTFail("Expected insufficientCash, got \(error)")
            }
            XCTAssertEqual(required, 20)
            XCTAssertEqual(available, 10)
        }

        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, 100)
    }

    func testCashHistoryIncludesNetDividendsWithoutDeductingTaxTwice() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = utcDate(day: 1)
        portfolio.startingCapitalGBP = 1_000
        let stock = makeStock(in: context)

        let dividend = DividendRecord(
            context: context,
            portfolio: portfolio,
            stock: stock,
            dividendEventID: UUID(),
            sharesHeld: 10,
            grossAmountGBP: 100,
            withholdingTaxGBP: 0,
            estimatedDividendTaxGBP: 20,
            paymentDate: utcDate(day: 4)
        )
        _ = TaxTransaction(
            context: context,
            portfolio: portfolio,
            eventType: .dividend,
            taxableAmountGBP: 100,
            estimatedTaxGBP: 20,
            taxYear: "2026/27",
            dividendRecordID: dividend.id
        )

        let service = PortfolioCashHistoryService()
        XCTAssertEqual(
            try service.cashBalance(
                for: portfolio, asOf: utcDate(day: 3), in: context
            ),
            1_000
        )
        XCTAssertEqual(
            try service.cashBalance(
                for: portfolio, asOf: utcDate(day: 4), in: context
            ),
            1_080
        )
        XCTAssertEqual(
            try service.availableCash(
                for: portfolio, asOf: utcDate(day: 4), in: context
            ),
            1_080
        )
    }


    func testSaleStoresExecutionAndPriceDatesAsUTCDays() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = utcDate(day: 1)
        let stock = makeStock(in: context)
        _ = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 10, fee: 0, day: 1
        )
        let noon = utcDate(day: 2).addingTimeInterval(12 * 60 * 60)

        let result = try InvestmentSaleService(banditFeeRate: 0).sell(
            stock: stock,
            from: portfolio,
            quantity: 5,
            pricePerShare: 12,
            exchangeRateToGBP: 1,
            marketPriceAsOf: noon,
            executedAt: noon,
            in: context
        )

        let expected = UTCDateBoundary.localCalendarDayAsUTC(for: noon)
        XCTAssertEqual(result.transaction.executedAt, expected)
        XCTAssertEqual(result.transaction.marketPriceAsOf, expected)
    }

    func testSameDateBuyIsReplayedBeforeSale() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = utcDate(day: 1)
        let stock = makeStock(in: context)

        // The sale is created and given its ID first, so ordering by ID alone
        // would replay it before the shares exist.
        let sale = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .sell, quantity: 5, price: 12, fee: 0, day: 2
        )
        try context.obtainPermanentIDs(for: [sale])
        let buy = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 10, fee: 0, day: 2
        )
        try context.obtainPermanentIDs(for: [buy])

        let history = try RealisedGainLossService().calculate(
            for: portfolio, stock: stock, in: context
        )

        XCTAssertEqual(history.endingQuantity, 5)
    }

    func testCurrentCashIncludesTradeDatedTodayBeforeUTCMidnight() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        portfolio.startingCapitalGBP = 1_000
        let stock = makeStock(in: context)

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var london = Calendar(identifier: .gregorian)
        london.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let tradeDate = try XCTUnwrap(
            utc.date(from: DateComponents(year: 2026, month: 7, day: 10))
        )
        portfolio.startDate = try XCTUnwrap(
            utc.date(from: DateComponents(year: 2026, month: 7, day: 1))
        )
        let trade = makeTrade(
            in: context, portfolio: portfolio, stock: stock,
            type: .buy, quantity: 10, price: 10, fee: 0, day: 1
        )
        trade.executedAt = tradeDate

        // 00:30 BST on 10 July is 23:30 UTC on 9 July.
        let cash = try PortfolioCashHistoryService().currentCashBalance(
            for: portfolio,
            now: tradeDate.addingTimeInterval(-30 * 60),
            localCalendar: london,
            in: context
        )

        XCTAssertEqual(cash, 900)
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
