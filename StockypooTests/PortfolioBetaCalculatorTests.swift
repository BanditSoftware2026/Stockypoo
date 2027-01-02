import XCTest
@testable import Stockypoo

final class PortfolioBetaCalculatorTests: XCTestCase {

    private let calculator = PortfolioBetaCalculator()

    func testBetaIsWeightedByValue() throws {
        let result = calculator.calculate(
            holdings: [holding(value: 300, beta: 1.2), holding(value: 100, beta: 0.4)],
            cashGBP: 0,
            unpricedHoldingCount: 0
        )

        XCTAssertEqual(try XCTUnwrap(result.beta), 1.0, accuracy: 0.000001)
        XCTAssertEqual(result.coveragePercent, 100, accuracy: 0.000001)
    }

    func testCashCountsAsZeroBeta() throws {
        let result = calculator.calculate(
            holdings: [holding(value: 750, beta: 1.2)],
            cashGBP: 250,
            unpricedHoldingCount: 0
        )

        XCTAssertEqual(try XCTUnwrap(result.beta), 0.9, accuracy: 0.000001)
        XCTAssertEqual(result.coveragePercent, 100, accuracy: 0.000001)
    }

    func testMissingBetaIsExcludedRatherThanTreatedAsZero() throws {
        let result = calculator.calculate(
            holdings: [holding(value: 300, beta: 1.5), holding(value: 100, beta: nil)],
            cashGBP: 0,
            unpricedHoldingCount: 2
        )

        XCTAssertEqual(try XCTUnwrap(result.beta), 1.5, accuracy: 0.000001)
        XCTAssertEqual(result.coveragePercent, 75, accuracy: 0.000001)
        XCTAssertEqual(result.unpricedHoldingCount, 2)
    }

    func testNoHoldingBetaIsUnavailableEvenWithCash() {
        let result = calculator.calculate(
            holdings: [holding(value: 100, beta: nil)],
            cashGBP: 500,
            unpricedHoldingCount: 0
        )

        XCTAssertNil(result.beta)
        XCTAssertTrue(result.hasPricedHoldings)
    }

    func testCashOnlyHasZeroBeta() throws {
        let result = calculator.calculate(
            holdings: [], cashGBP: 500, unpricedHoldingCount: 0
        )

        XCTAssertEqual(try XCTUnwrap(result.beta), 0, accuracy: 0.000001)
        XCTAssertFalse(result.hasPricedHoldings)
    }

    func testCashWithOnlyUnpricedHoldingsIsUnavailable() {
        let result = calculator.calculate(
            holdings: [], cashGBP: 500, unpricedHoldingCount: 1
        )

        XCTAssertNil(result.beta)
    }

    func testNoHoldingsAndNoCashIsUnavailable() {
        let result = calculator.calculate(
            holdings: [], cashGBP: 0, unpricedHoldingCount: 0
        )

        XCTAssertNil(result.beta)
    }

    func testNegativeCashDoesNotInflateBeta() throws {
        let result = calculator.calculate(
            holdings: [holding(value: 100, beta: 1)],
            cashGBP: -50,
            unpricedHoldingCount: 0
        )

        XCTAssertEqual(try XCTUnwrap(result.beta), 1, accuracy: 0.000001)
    }

    private func holding(value: Decimal, beta: Double?) -> PortfolioRiskHoldingExposure {
        PortfolioRiskHoldingExposure(
            stockID: UUID(), symbol: "AAA", companyName: "Example",
            countryCode: "GB", assetType: "stock", beta: beta, valueGBP: value
        )
    }
}
