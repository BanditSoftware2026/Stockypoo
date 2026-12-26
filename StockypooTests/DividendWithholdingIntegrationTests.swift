import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class DividendWithholdingIntegrationTests: XCTestCase {

    @MainActor
    func testStoresEstimateWithoutChangingCashOrWithholding() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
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
        XCTAssertEqual(record.withholdingTaxGBP?.decimalValue, .zero)
        XCTAssertEqual(record.netAmountGBP?.decimalValue, 8)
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
