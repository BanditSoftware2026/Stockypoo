import Foundation
import XCTest
@testable import Stockypoo

final class DividendWithholdingCalculatorTests: XCTestCase {
    private let calculator = DividendWithholdingCalculator()
    private let rate = Decimal(string: "0.15")!

    func testVerifiedCountryProducesSnapshotReadyEstimate() {
        XCTAssertEqual(
            calculate(country: " us "),
            estimate(amount: 15, country: "US")
        )
    }

    func testActualAmountWinsEvenWhenZeroAndWithoutDataset() {
        let input = makeInput(country: "US", actual: 0)

        XCTAssertEqual(calculator.calculate(input, using: nil), .actual(amount: 0))
    }

    func testInvalidAmountsAreRejected() {
        XCTAssertEqual(calculate(gross: -1), .unavailable(.invalidAmount))
        XCTAssertEqual(calculate(actual: -1), .unavailable(.invalidAmount))
        XCTAssertEqual(calculate(actual: 101), .unavailable(.invalidAmount))
        XCTAssertEqual(calculate(country: "AU", franked: 2), .unavailable(.invalidAmount))
    }

    func testUnsupportedCasesExplainWhy() {
        XCTAssertEqual(calculate(country: nil), .unavailable(.missingCountry))
        XCTAssertEqual(calculate(country: "GB"), .unavailable(.ukStock))
        XCTAssertEqual(calculate(isADR: true), .unavailable(.americanDepositaryReceipt))
        XCTAssertEqual(calculate(isSpecial: true), .unavailable(.specialDistribution))
        XCTAssertEqual(calculate(country: "NL"), .unavailable(.noRate))
        XCTAssertEqual(calculate(country: "CA"), .unavailable(.unverifiedRate))
        XCTAssertEqual(
            calculator.calculate(makeInput(country: "US"), using: nil),
            .unavailable(.datasetUnavailable)
        )
    }

    func testAustralianDividendNeedsKnownFranking() {
        XCTAssertEqual(calculate(country: "AU"), .unavailable(.frankingUnknown))
    }

    func testAustralianRateAppliesOnlyToUnfrankedPortion() {
        XCTAssertEqual(
            calculate(country: "AU", franked: Decimal(string: "0.6")),
            estimate(amount: 6, country: "AU")
        )
        XCTAssertEqual(
            calculate(country: "AU", franked: 1),
            estimate(amount: 0, country: "AU")
        )
    }

    private func calculate(
        country: String? = "US",
        gross: Decimal = 100,
        actual: Decimal? = nil,
        franked: Decimal? = nil,
        isSpecial: Bool = false,
        isADR: Bool = false
    ) -> DividendWithholdingResult {
        calculator.calculate(
            makeInput(
                country: country,
                gross: gross,
                actual: actual,
                franked: franked,
                isSpecial: isSpecial,
                isADR: isADR
            ),
            using: makeDataset()
        )
    }

    private func makeInput(
        country: String?,
        gross: Decimal = 100,
        actual: Decimal? = nil,
        franked: Decimal? = nil,
        isSpecial: Bool = false,
        isADR: Bool = false
    ) -> DividendWithholdingInput {
        DividendWithholdingInput(
            countryCode: country,
            grossAmount: gross,
            actualWithholding: actual,
            frankedFraction: franked,
            isSpecialDistribution: isSpecial,
            isKnownADR: isADR
        )
    }

    private func estimate(amount: Decimal, country: String) -> DividendWithholdingResult {
        .estimate(
            DividendWithholdingEstimate(
                rate: rate,
                amount: amount,
                countryCode: country,
                datasetVersion: "2026-12-22"
            )
        )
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
                makeRecord("US", status: "verified"),
                makeRecord("AU", status: "verified"),
                makeRecord("CA", status: "reviewRequired")
            ]
        )
    }

    private func makeRecord(_ country: String, status: String) -> DividendWithholdingRateRecord {
        DividendWithholdingRateRecord(
            sourceCountry: country,
            treatyRate: rate,
            article: nil,
            hmrcManualReference: nil,
            sourceURL: nil,
            treatyTextURL: nil,
            detailSourceURL: nil,
            reviewStatus: status
        )
    }
}
