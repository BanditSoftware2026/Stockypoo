import Foundation
import XCTest
import CoreData
@testable import Stockypoo

// MARK: - Engine (no Core Data)

final class Section104EngineTests: XCTestCase {

    func testPoolUsesAverageCost() {
        let sale = entry(.disposal, 600, 3600, 2026, 8, 1)
        let output = Section104.calculate([
            entry(.acquisition, 1000, 4000, 2026, 6, 1),
            entry(.acquisition, 500, 2500, 2026, 7, 1),
            sale
        ])

        let result = output.disposals[0]
        XCTAssertEqual(result.matches.map(\.rule), [.pool])
        XCTAssertEqual(result.allowableCost, 2600)
        XCTAssertEqual(result.gain, 1000)
        XCTAssertEqual(output.pool, Section104.PoolState(quantity: 900, cost: 3900))
        XCTAssertEqual(result.poolAfter, output.pool)
    }

    func testSameDayRuleMatchesBeforeThePool() {
        let output = Section104.calculate([
            opening(100, 500, 2026, 5, 1),
            entry(.acquisition, 100, 1000, 2026, 6, 1, hour: 9),
            entry(.disposal, 100, 1200, 2026, 6, 1, hour: 14)
        ])

        let result = output.disposals[0]
        XCTAssertEqual(result.matches.map(\.rule), [.sameDay])
        XCTAssertEqual(result.allowableCost, 1000)
        XCTAssertEqual(result.gain, 200)
        XCTAssertEqual(output.pool, Section104.PoolState(quantity: 100, cost: 500))
    }

    func testThirtyDayRuleMatchesLaterPurchaseThenPool() {
        let output = Section104.calculate([
            opening(1000, 4000, 2026, 5, 1),
            entry(.disposal, 600, 3600, 2026, 8, 1),
            entry(.acquisition, 200, 1200, 2026, 8, 10)
        ])

        let result = output.disposals[0]
        XCTAssertEqual(result.matches.map(\.rule), [.thirtyDay, .pool])
        XCTAssertEqual(result.matches[0].quantity, 200)
        XCTAssertEqual(result.matches[0].allowableCost, 1200)
        XCTAssertEqual(result.matches[1].quantity, 400)
        XCTAssertEqual(result.matches[1].allowableCost, 1600)
        XCTAssertEqual(result.gain, 800)
        XCTAssertEqual(output.pool, Section104.PoolState(quantity: 600, cost: 2400))
    }

    func testThirtyDayWindowIncludesDay30ButNotDay31() {
        let base = [
            opening(1000, 4000, 2026, 5, 1),
            entry(.disposal, 600, 3600, 2026, 8, 1)
        ]

        // Aug 31 is 30 days after Aug 1.
        let inside = Section104.calculate(base + [entry(.acquisition, 200, 1200, 2026, 8, 31)])
        XCTAssertEqual(inside.disposals[0].matches.map(\.rule), [.thirtyDay, .pool])

        // Sep 1 is 31 days after.
        let outside = Section104.calculate(base + [entry(.acquisition, 200, 1200, 2026, 9, 1)])
        XCTAssertEqual(outside.disposals[0].matches.map(\.rule), [.pool])
        XCTAssertEqual(outside.disposals[0].gain, 1200)
        XCTAssertEqual(outside.pool, Section104.PoolState(quantity: 600, cost: 2800))
    }

    func testSplitsAreAppliedToEarlierTradesOnly() {
        let entries = [
            entry(.acquisition, 10, 100, 2026, 6, 1),
            entry(.disposal, 20, 150, 2026, 6, 3)
        ]
        let split = Section104.Split(date: utc(2026, 6, 2), ratio: 4)
        let output = Section104.calculate(Section104.normalised(entries, splits: [split]))

        let result = output.disposals[0]
        XCTAssertEqual(result.allowableCost, 50)   // 20 of 40 shares at 100 total cost
        XCTAssertEqual(result.gain, 100)
        XCTAssertEqual(output.pool, Section104.PoolState(quantity: 20, cost: 50))
    }

    func testOpeningBalanceIsNotMatchedBySameDayRule() {
        let output = Section104.calculate([
            opening(100, 1000, 2026, 6, 1),
            entry(.disposal, 100, 1500, 2026, 6, 1)
        ])

        XCTAssertEqual(output.disposals[0].matches.map(\.rule), [.pool])
        XCTAssertEqual(output.disposals[0].gain, 500)
    }

    func testReportsUnmatchedShares() {
        let output = Section104.calculate([entry(.disposal, 10, 100, 2026, 6, 1)])
        XCTAssertEqual(output.disposals[0].unmatchedQuantity, 10)
    }

    func testTaxYearBoundaries() {
        XCTAssertEqual(Section104.taxYearLabel(for: london(2026, 4, 5)), "2025/26")
        XCTAssertEqual(Section104.taxYearLabel(for: london(2026, 4, 6)), "2026/27")
        XCTAssertEqual(Section104.taxYearLabel(for: london(2027, 4, 5)), "2026/27")
        XCTAssertEqual(Section104.taxYearLabel(for: london(2027, 4, 6)), "2027/28")
    }

    // MARK: Helpers

    private func entry(
        _ kind: Section104.EntryKind,
        _ quantity: Decimal,
        _ value: Decimal,
        _ year: Int, _ month: Int, _ day: Int,
        hour: Int = 10
    ) -> Section104.Entry {
        Section104.Entry(
            id: UUID(),
            date: Calendar.london.date(from: DateComponents(
                year: year, month: month, day: day, hour: hour
            ))!,
            kind: kind,
            quantity: quantity,
            value: value
        )
    }

    /// Opening balances are stored as UTC-midnight dates.
    private func opening(
        _ quantity: Decimal,
        _ value: Decimal,
        _ year: Int, _ month: Int, _ day: Int
    ) -> Section104.Entry {
        Section104.Entry(
            id: UUID(),
            date: utc(year, month, day),
            kind: .openingBalance,
            quantity: quantity,
            value: value
        )
    }

    private func utc(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func london(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.london.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }
}

// MARK: - Calculator and processing (in-memory Core Data)

final class Section104GainCalculatorTests: XCTestCase {

    func testPoolsTheSameStockAcrossPortfolios() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let a = makePortfolio(in: context, name: "A")
        let b = makePortfolio(in: context, name: "B")
        let stock = makeStock(in: context)

        makeTrade(in: context, portfolio: a, stock: stock, type: .buy, quantity: 100, price: 10, day: 1)
        makeTrade(in: context, portfolio: b, stock: stock, type: .buy, quantity: 100, price: 20, day: 2)
        let sale = makeTrade(in: context, portfolio: a, stock: stock, type: .sell, quantity: 100, price: 15, day: 3)

        // Per-portfolio average cost would report a £500 gain for portfolio A.
        let perPortfolio = try RealisedGainLossService().calculate(for: a, stock: stock, in: context)
        XCTAssertEqual(perPortfolio.sales.first?.realisedGainLossGBP, 500)

        // Pooled across both portfolios: average cost is £15, so no gain.
        let pooled = try Section104GainCalculator().calculate(for: stock, in: context)
        let result = try XCTUnwrap(pooled.sales.first { $0.transactionID == sale.id })
        XCTAssertEqual(result.costBasisDisposedGBP, 1500)
        XCTAssertEqual(result.realisedGainLossGBP, 0)
        XCTAssertEqual(pooled.endingPoolQuantity, 100)
        XCTAssertEqual(pooled.endingPoolCostBasisGBP, 1500)
    }

    func testThirtyDayRuleMatchesAPurchaseInAnotherPortfolio() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let a = makePortfolio(in: context, name: "A")
        let b = makePortfolio(in: context, name: "B")
        let stock = makeStock(in: context)

        makeTrade(in: context, portfolio: a, stock: stock, type: .buy, quantity: 100, price: 10, day: 1)
        let sale = makeTrade(in: context, portfolio: a, stock: stock, type: .sell, quantity: 100, price: 15, day: 3)
        makeTrade(in: context, portfolio: b, stock: stock, type: .buy, quantity: 50, price: 12, day: 10)

        let pooled = try Section104GainCalculator().calculate(for: stock, in: context)
        let result = try XCTUnwrap(pooled.sales.first { $0.transactionID == sale.id })

        // 50 shares matched to B's £600 purchase, 50 from the pool at £10 = £500.
        XCTAssertEqual(result.costBasisDisposedGBP, 1100)
        XCTAssertEqual(result.realisedGainLossGBP, 400)
    }

    func testOpeningBalanceJoinsThePoolOnItsOwnDate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let portfolio = makePortfolio(in: context, name: "A")
        let stock = makeStock(in: context)

        _ = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 100,
            averageCostPerShareGBP: 5,
            openingBalanceAsOf: utcDate(day: 1)
        )
        let sale = makeTrade(in: context, portfolio: portfolio, stock: stock, type: .sell, quantity: 40, price: 8, day: 2)

        let pooled = try Section104GainCalculator().calculate(for: stock, in: context)
        let result = try XCTUnwrap(pooled.sales.first { $0.transactionID == sale.id })
        XCTAssertEqual(result.costBasisDisposedGBP, 200)
        XCTAssertEqual(result.realisedGainLossGBP, 120)
        XCTAssertEqual(pooled.endingPoolQuantity, 60)
        XCTAssertEqual(pooled.endingPoolCostBasisGBP, 300)
    }

    func testProcessingServiceRecordsThePooledGain() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let a = makePortfolio(in: context, name: "A")
        let b = makePortfolio(in: context, name: "B")
        let stock = makeStock(in: context)

        makeTrade(in: context, portfolio: a, stock: stock, type: .buy, quantity: 100, price: 10, day: 1)
        makeTrade(in: context, portfolio: b, stock: stock, type: .buy, quantity: 100, price: 20, day: 2)
        makeTrade(in: context, portfolio: a, stock: stock, type: .sell, quantity: 100, price: 15, day: 3)

        let history = try RealisedGainLossService().calculate(for: a, stock: stock, in: context)
        _ = try RealisedGainLossProcessingService().process(
            history,
            for: a,
            stock: stock,
            taxYearDate: utcDate(day: 3),
            in: context
        )

        let request: NSFetchRequest<TaxTransaction> = TaxTransaction.fetchRequest()
        request.predicate = NSPredicate(format: "portfolio == %@", a)
        let records = try context.fetch(request)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual((records[0].taxableAmountGBP ?? .zero).decimalValue, 0)
    }

    func testTaxYearResolverIncludesSalesInTheThirtyDaysBeforeAPurchase() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let portfolio = makePortfolio(in: context, name: "A")
        let other = makePortfolio(in: context, name: "B")
        let stock = makeStock(in: context)

        makeTrade(in: context, portfolio: portfolio, stock: stock, type: .buy, quantity: 100, price: 10, day: 1)
        makeTrade(in: context, portfolio: portfolio, stock: stock, type: .sell, quantity: 10, price: 12, day: 5)
        makeTrade(in: context, portfolio: other, stock: stock, type: .buy, quantity: 10, price: 12, day: 20)

        // A purchase on day 20 can re-match the day-5 sale, and so the sale's tax year
        // must be rebuilt even though it happened before the purchase.
        let dates = try Section104TaxYearResolver().saleDates(
            for: stock,
            from: utcDate(day: 20),
            in: context
        )
        XCTAssertEqual(dates, [utcDate(day: 5)])
    }

    func testPreviewMatchesTheRecordedSale() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let a = makePortfolio(in: context, name: "A")
        let b = makePortfolio(in: context, name: "B")
        let stock = makeStock(in: context)

        makeTrade(in: context, portfolio: a, stock: stock, type: .buy, quantity: 100, price: 10, day: 1)
        makeTrade(in: context, portfolio: b, stock: stock, type: .buy, quantity: 100, price: 20, day: 2)

        // 100 shares at £15 less a £7.50 fee is £1,492.50 net.
        let preview = try XCTUnwrap(try Section104GainCalculator().previewSale(
            for: stock,
            quantity: 100,
            netProceedsGBP: Decimal(string: "1492.5")!,
            executedAt: utcDate(day: 3),
            in: context
        ))
        XCTAssertNil(preview.transactionID)

        let sale = makeTrade(
            in: context, portfolio: a, stock: stock,
            type: .sell, quantity: 100, price: 15, fee: Decimal(string: "7.5")!, day: 3
        )
        let recorded = try Section104GainCalculator().calculate(for: stock, in: context)
        let explanation = try XCTUnwrap(recorded.explanations[try XCTUnwrap(sale.id)])

        XCTAssertEqual(preview.gainGBP, explanation.gainGBP)
        XCTAssertEqual(preview.allowableCostGBP, explanation.allowableCostGBP)
        XCTAssertEqual(preview.lines.map(\.rule), explanation.lines.map(\.rule))
        XCTAssertEqual(preview.gainGBP, Decimal(string: "-7.5")!)
    }

    func testSaleTaxEstimateOnlyTaxesGainAboveTheExemption() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let a = makePortfolio(in: context, name: "A")
        let stock = makeStock(in: context)
        makeTrade(in: context, portfolio: a, stock: stock, type: .buy, quantity: 1000, price: 10, day: 1)
        makeTrade(in: context, portfolio: a, stock: stock, type: .sell, quantity: 100, price: 30, day: 2)

        // Pin this calculation test to its intended historical assumptions rather
        // than relying on whatever defaults the persistence seeder currently uses.
        let rulesRequest: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
        rulesRequest.fetchLimit = 1
        rulesRequest.predicate = NSPredicate(format: "taxYear == %@", "2026/27")
        let rules = try XCTUnwrap(try context.fetch(rulesRequest).first)
        rules.annualCGTExemptionGBP = NSDecimalNumber(value: 3_000)
        rules.capitalGainsTaxRate = NSDecimalNumber(string: "0.4")

        let estimate = try XCTUnwrap(try RealisedGainLossProcessingService().estimateTax(
            forSaleOf: 100,
            of: stock,
            netProceedsGBP: 4000,
            executedAt: utcDate(day: 3),
            in: context
        ))

        // The earlier £2,000 gain leaves £1,000 of the £3,000 exemption.
        XCTAssertEqual(estimate.yearGainBeforeGBP, 2000)
        XCTAssertEqual(estimate.yearGainAfterGBP, 5000)
        XCTAssertEqual(estimate.estimatedTaxGBP, 800)
    }

    func testSaleTaxEstimateIsNegativeWhenALossGivesTaxBack() {
        let estimate = SaleTaxEstimate(
            yearGainBeforeGBP: 8000,
            yearGainAfterGBP: 6000,
            annualExemptionGBP: 5000,
            taxRate: Decimal(string: "0.4")!
        )
        XCTAssertEqual(estimate.estimatedTaxGBP, -800)
    }

    func testPreviewIsNilWhenTheLedgerCannotCoverTheSale() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let a = makePortfolio(in: context, name: "A")
        let stock = makeStock(in: context)
        makeTrade(in: context, portfolio: a, stock: stock, type: .buy, quantity: 10, price: 10, day: 1)

        let preview = try Section104GainCalculator().previewSale(
            for: stock,
            quantity: 50,
            netProceedsGBP: 500,
            executedAt: utcDate(day: 3),
            in: context
        )
        XCTAssertNil(preview)
    }

    func testExplanationListsEachMatchingRule() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let a = makePortfolio(in: context, name: "A")
        let b = makePortfolio(in: context, name: "B")
        let stock = makeStock(in: context)

        makeTrade(in: context, portfolio: a, stock: stock, type: .buy, quantity: 100, price: 10, day: 1)
        let sale = makeTrade(in: context, portfolio: a, stock: stock, type: .sell, quantity: 100, price: 15, day: 3)
        makeTrade(in: context, portfolio: b, stock: stock, type: .buy, quantity: 50, price: 12, day: 10)

        let history = try Section104GainCalculator().calculate(for: stock, in: context)
        let explanation = try XCTUnwrap(history.explanations[try XCTUnwrap(sale.id)])

        XCTAssertEqual(explanation.lines.map(\.rule), [.thirtyDay, .pool])
        XCTAssertEqual(explanation.lines.map(\.quantity), [50, 50])
        XCTAssertEqual(explanation.lines.map(\.costGBP), [600, 500])
        XCTAssertEqual(explanation.gainGBP, 400)
    }

    func testExplanationQuantitiesUseUnitsFromTheDayOfTheSale() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let a = makePortfolio(in: context, name: "A")
        let stock = makeStock(in: context)

        makeTrade(in: context, portfolio: a, stock: stock, type: .buy, quantity: 10, price: 10, day: 1)
        let sale = makeTrade(in: context, portfolio: a, stock: stock, type: .sell, quantity: 5, price: 12, day: 2)
        _ = StockSplitEvent(
            context: context,
            stock: stock,
            effectiveDate: utcDate(day: 3),
            numerator: 4,
            denominator: 1,
            sourceIdentifier: "test-provider"
        )

        let history = try Section104GainCalculator().calculate(for: stock, in: context)
        let explanation = try XCTUnwrap(history.explanations[try XCTUnwrap(sale.id)])

        // The 4-for-1 split came after the sale, but the user sold 5 shares, not 20.
        XCTAssertEqual(explanation.lines.map(\.quantity), [5])
        XCTAssertEqual(explanation.lines.map(\.costGBP), [50])
        XCTAssertEqual(explanation.lines[0].costPerShareGBP, 10)
    }

    func testSaleServiceReportsThePooledGainAndExplanation() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let a = makePortfolio(in: context, name: "A")
        let b = makePortfolio(in: context, name: "B")
        let stock = makeStock(in: context)

        makeTrade(in: context, portfolio: a, stock: stock, type: .buy, quantity: 100, price: 10, day: 1)
        makeTrade(in: context, portfolio: b, stock: stock, type: .buy, quantity: 100, price: 20, day: 2)
        let holding = Holding(
            context: context,
            portfolio: a,
            stock: stock,
            quantity: 100,
            averageCostPerShareGBP: 10
        )
        holding.openingBalanceQuantityDecimal = .zero
        holding.openingBalanceCostBasisGBPDecimal = .zero

        let result = try InvestmentSaleService().sell(
            stock: stock,
            from: a,
            quantity: 100,
            pricePerShare: 15,
            exchangeRateToGBP: 1,
            marketPriceAsOf: utcDate(day: 3),
            executedAt: utcDate(day: 3),
            in: context
        )

        // Pooled average cost across both portfolios is £15 a share, not portfolio A's £10.
        XCTAssertEqual(result.realisedSale.costBasisDisposedGBP, 1500)
        XCTAssertEqual(
            result.realisedSale.realisedGainLossGBP,
            result.realisedSale.netProceedsGBP - 1500
        )
        let explanation = try XCTUnwrap(result.taxExplanation)
        XCTAssertEqual(explanation.lines.map(\.rule), [.pool])
        XCTAssertEqual(explanation.gainGBP, result.realisedSale.realisedGainLossGBP)
    }

    // MARK: Helpers

    private func makePortfolio(in context: NSManagedObjectContext, name: String) -> Portfolio {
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
        fee: Decimal = 0,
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

// MARK: - Tax Summary allocation

final class SaleTaxAllocationTests: XCTestCase {

    func testFirstSaleUsesTheExemptionAndLaterBreakEvenSaleUsesNone() throws {
        let gains: [Decimal] = [5_000, 0]

        let first = try XCTUnwrap(SaleTaxAllocation.make(
            gains: gains, index: 0, annualExemptionGBP: 3_000
        ))
        XCTAssertEqual(first.gainBeforeGBP, 0)
        XCTAssertEqual(first.gainAfterGBP, 5_000)
        XCTAssertEqual(first.exemptionUsedBySaleGBP, 3_000)
        XCTAssertEqual(first.taxableGainAfterGBP, 2_000)

        let second = try XCTUnwrap(SaleTaxAllocation.make(
            gains: gains, index: 1, annualExemptionGBP: 3_000
        ))
        XCTAssertEqual(second.gainBeforeGBP, 5_000)
        XCTAssertEqual(second.exemptionUsedBySaleGBP, 0)
        XCTAssertEqual(second.taxableGainAfterGBP, 2_000)
    }

    func testLaterLossReducesTaxableGainButNotAFullyUsedExemption() throws {
        let loss = try XCTUnwrap(SaleTaxAllocation.make(
            gains: [7_000, -2_000], index: 1, annualExemptionGBP: 3_000
        ))
        XCTAssertEqual(loss.gainAfterGBP, 5_000)
        XCTAssertEqual(loss.taxableGainAfterGBP, 2_000)
        // Gains of 7,000 already used all 3,000 of the exemption and still do after the loss.
        XCTAssertEqual(loss.exemptionUsedBySaleGBP, 0)
    }

    func testLaterLossFreesExemptionWhenTheYearDropsBelowIt() throws {
        let loss = try XCTUnwrap(SaleTaxAllocation.make(
            gains: [4_000, -2_000], index: 1, annualExemptionGBP: 3_000
        ))
        // Exemption used falls from 3,000 (on 4,000 of gains) to 2,000 (on 2,000).
        XCTAssertEqual(loss.exemptionUsedBySaleGBP, -1_000)
        XCTAssertEqual(loss.taxableGainAfterGBP, 0)
    }

    func testSmallYearTotalOnlyUsesPartOfTheExemption() throws {
        let allocation = try XCTUnwrap(SaleTaxAllocation.make(
            gains: [1_000, 500], index: 1, annualExemptionGBP: 3_000
        ))
        XCTAssertEqual(allocation.exemptionUsedBySaleGBP, 500)
        XCTAssertEqual(allocation.taxableGainAfterGBP, 0)
    }

    func testOutOfRangeIndexReturnsNil() {
        XCTAssertNil(SaleTaxAllocation.make(gains: [100], index: 3, annualExemptionGBP: 3_000))
    }
}

final class AssetWordingTests: XCTestCase {

    func testCryptoIsCountedInUnitsAndSharesInShares() {
        XCTAssertEqual(AssetType.crypto.unitName, "unit")
        XCTAssertEqual(AssetType.stock.unitName, "share")
        XCTAssertEqual(
            Section104.MatchRule.sameDay.explanation(for: .crypto),
            "Matched to units bought on the same day."
        )
    }

    func testSmallPricesAndQuantitiesAreNotRoundedAway() {
        let locale = Locale(identifier: "en_GB")
        let price = Decimal(12345) / Decimal(1_000_000_000)
        let quantity = Decimal(1) / Decimal(100_000)

        XCTAssertTrue(price.formattedPrice(currencyCode: "GBP", locale: locale).contains("0.000012345"))
        XCTAssertEqual((Decimal(1) / 2).formattedPrice(currencyCode: "GBP", locale: locale), "£0.50")
        XCTAssertEqual(quantity.formattedQuantity(locale: locale), "0.00001")
    }
}
