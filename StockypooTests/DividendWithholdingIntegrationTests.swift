import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class DividendWithholdingIntegrationTests: XCTestCase {

    @MainActor
    func testDeductsEstimatedWithholdingWithinAllowance() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let portfolio = makeHoldingWithDueDividend(in: context)

        var service = DividendAutoProcessingService()
        let dataset = makeDataset()
        service.loadWithholdingRates = { dataset }
        _ = try await service.processMaturedDividends(in: context, asOf: date(2026, 6, 20))

        let request: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
        let record = try XCTUnwrap(context.fetch(request).first)

        XCTAssertEqual(record.withholdingEstimateAmountGBP?.decimalValue, Decimal(string: "1.2"))
        XCTAssertEqual(record.withholdingEstimateRate?.decimalValue, Decimal(string: "0.15"))
        XCTAssertEqual(record.withholdingEstimateCountryCode, "US")
        XCTAssertEqual(record.withholdingEstimateDatasetVersion, "2026-12-22")
        XCTAssertEqual(record.withholdingTaxGBP?.decimalValue, Decimal(string: "1.2"))
        XCTAssertEqual(record.estimatedDividendTaxGBP?.decimalValue, .zero)
        XCTAssertEqual(record.netAmountGBP?.decimalValue, Decimal(string: "6.8"))
        // 1,000 starting capital, less the 80 purchase, plus the net dividend.
        XCTAssertEqual(portfolio.cashBalanceGBP?.decimalValue, Decimal(string: "926.8"))
    }

    @MainActor
    func testHigherRateDividendAboveAllowanceIsCreditedForWithholding() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let rulesRequest: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
        rulesRequest.predicate = NSPredicate(format: "taxYear == %@", "2026/27")
        let rules = try XCTUnwrap(context.fetch(rulesRequest).first)
        rules.dividendTaxRate = NSDecimalNumber(string: "0.3575")
        rules.dividendAllowanceGBP = .zero
        let portfolio = makeHoldingWithDueDividend(in: context)

        var service = DividendAutoProcessingService()
        let dataset = makeDataset()
        service.loadWithholdingRates = { dataset }
        _ = try await service.processMaturedDividends(in: context, asOf: date(2026, 6, 20))

        let request: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
        let record = try XCTUnwrap(context.fetch(request).first)

        // Gross 8: UK tax 2.86 less the 1.20 withheld.
        XCTAssertEqual(record.withholdingTaxGBP?.decimalValue, Decimal(string: "1.2"))
        XCTAssertEqual(record.estimatedDividendTaxGBP?.decimalValue, Decimal(string: "1.66"))
        XCTAssertEqual(record.netAmountGBP?.decimalValue, Decimal(string: "5.14"))
        XCTAssertEqual(portfolio.cashBalanceGBP?.decimalValue, Decimal(string: "925.14"))
    }

    func testHigherRateTaxIsReducedByForeignTaxCredit() {
        let higherRateTax = Decimal(string: "35.75")!

        XCTAssertEqual(
            DividendForeignTaxCredit.ukTax(beforeCredit: higherRateTax, withheld: 15, treatyAmount: 15),
            Decimal(string: "20.75")
        )
        XCTAssertEqual(
            DividendForeignTaxCredit.ukTax(beforeCredit: 0, withheld: 15, treatyAmount: 15),
            0
        )
        XCTAssertEqual(
            DividendForeignTaxCredit.ukTax(beforeCredit: higherRateTax, withheld: 30, treatyAmount: 15),
            Decimal(string: "20.75")
        )
        XCTAssertEqual(
            DividendForeignTaxCredit.ukTax(beforeCredit: higherRateTax, withheld: 15, treatyAmount: nil),
            higherRateTax
        )
    }

    func testRowTextMarksDeductedEstimate() throws {
        let text = try XCTUnwrap(DividendWithholdingRowText.estimate(
            countryCode: "US",
            actualGBP: 15,
            item: item(15, paid: date(2026, 12, 23)),
            rate: Decimal(string: "0.15")
        ))

        XCTAssertTrue(text.hasSuffix("· deducted"))
    }

    @MainActor
    func testBackfillAddsOnlyMissingEstimateFields() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let stock = Stock(
            context: context,
            symbol: "TEST",
            companyName: "Test Inc",
            exchangeCode: "NASDAQ",
            countryCode: "US",
            currencyCode: "USD"
        )
        let event = MarketDividendEvent(
            context: context,
            stock: stock,
            exDate: date(2026, 6, 1),
            amountPerShare: 1,
            currencyCode: "USD",
            paymentDate: date(2026, 6, 15),
            sourceIdentifier: "test-provider"
        )
        let record = DividendRecord(context: context)
        record.id = UUID()
        record.stock = stock
        record.dividendEventID = event.id
        record.paymentDate = date(2026, 6, 15)
        record.grossAmountGBP = 100
        record.netAmountGBP = 100

        let service = DividendWithholdingBackfillService()
        XCTAssertEqual(try service.backfill(in: context, using: makeDataset()), 1)
        XCTAssertEqual(try service.backfill(in: context, using: makeDataset()), 0)
        XCTAssertEqual(record.withholdingEstimateAmountGBP?.decimalValue, 15)
        XCTAssertEqual(record.netAmountGBP?.decimalValue, 100)
        XCTAssertEqual(record.withholdingTaxGBP?.decimalValue, .zero)
    }

    func testRowTextIsOmittedForUKAndActualDeductions() {
        let missing = item(nil, paid: date(2026, 6, 15))

        XCTAssertNil(DividendWithholdingRowText.estimate(
            countryCode: "GB", actualGBP: 0, item: missing, rate: nil
        ))
        XCTAssertNil(DividendWithholdingRowText.estimate(
            countryCode: "US", actualGBP: 1, item: missing, rate: nil
        ))
        XCTAssertEqual(
            DividendWithholdingRowText.estimate(
                countryCode: "US", actualGBP: 0, item: missing, rate: nil
            ),
            "Treaty-rate estimate unavailable"
        )
    }

    func testSummaryCountsMissingAndBackfilledEstimates() {
        let summary = DividendWithholdingSummary(items: [
            item(3, paid: date(2026, 6, 15)),
            item(0, paid: date(2026, 12, 23)),
            item(nil, paid: date(2026, 6, 15))
        ])

        XCTAssertEqual(summary.totalGBP, 3)
        XCTAssertEqual(summary.estimatedCount, 2)
        XCTAssertEqual(summary.dividendCount, 3)
        XCTAssertEqual(summary.backfilledCount, 1)
    }

    /// Ten US shares with a $1 dividend converted at 0.8, so gross is 8 GBP.
    private func makeHoldingWithDueDividend(in context: NSManagedObjectContext) -> Portfolio {
        let portfolio = Portfolio(
            context: context,
            name: "Test",
            startingCapitalGBP: 1_000,
            startDate: date(2025, 1, 1)
        )
        let stock = Stock(
            context: context,
            symbol: "TEST",
            companyName: "Test Inc",
            exchangeCode: "NASDAQ",
            countryCode: "US",
            currencyCode: "USD"
        )

        _ = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: .buy,
            quantity: 10,
            pricePerShare: 10,
            tradeCurrencyCode: "USD",
            exchangeRateToGBP: Decimal(string: "0.8")!,
            executedAt: date(2025, 2, 1)
        )
        _ = MarketDividendEvent(
            context: context,
            stock: stock,
            exDate: date(2026, 6, 1),
            amountPerShare: 1,
            currencyCode: "USD",
            paymentDate: date(2026, 6, 15),
            sourceIdentifier: "test-provider"
        )
        _ = ExchangeRate(
            context: context,
            rateDate: date(2026, 6, 15),
            baseCurrencyCode: "USD",
            quoteCurrencyCode: "GBP",
            rate: Decimal(string: "0.8")!,
            sourceIdentifier: "test-provider"
        )

        return portfolio
    }

    private func item(_ amount: Decimal?, paid: Date) -> DividendWithholdingSummary.Item {
        .init(estimateGBP: amount, paymentDate: paid, datasetVersion: "2026-12-22")
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func makeDataset() -> DividendWithholdingRateDataset {
        DividendWithholdingRateDataset(
            schemaVersion: 1,
            investorResidenceCountry: "GB",
            incomeType: "dividend",
            rateBasis: "ukTreatyPortfolioMaximum",
            description: "Test data",
            generatedAt: "2026-12-22",
            sourceAuthority: "HM Revenue & Customs",
            records: [
                DividendWithholdingRateRecord(
                    sourceCountry: "US",
                    treatyRate: Decimal(string: "0.15")!,
                    article: nil,
                    hmrcManualReference: nil,
                    sourceURL: nil,
                    treatyTextURL: nil,
                    detailSourceURL: nil,
                    reviewStatus: "verified"
                )
            ]
        )
    }
}
