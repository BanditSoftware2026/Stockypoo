import XCTest
@testable import Stockypoo

final class PortfolioRiskCalculatorTests: XCTestCase {

    private let calculator = PortfolioRiskCalculator()
    private let concentrationCalculator = PortfolioRiskConcentrationCalculator()

    func testDailyReturnsUsesTradingDatesAndConsecutiveCompleteValuations() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let calendar = utcCalendar
        let dayOne = calendar.date(byAdding: .day, value: 1, to: start)!
        let dayTwo = calendar.date(byAdding: .day, value: 2, to: start)!
        let points = [
            PortfolioRiskValuePoint(date: start, valueGBP: 100),
            PortfolioRiskValuePoint(date: dayOne, valueGBP: 105),
            PortfolioRiskValuePoint(date: dayTwo, valueGBP: 110)
        ]

        let returns = calculator.dailyReturns(
            from: points,
            tradingDates: [
                UTCDateBoundary.startOfDay(for: start),
                UTCDateBoundary.startOfDay(for: dayOne),
                UTCDateBoundary.startOfDay(for: dayTwo)
            ]
        )

        XCTAssertEqual(returns.count, 2)
        XCTAssertEqual(returns[0].dailyReturn, 0.05, accuracy: 0.000001)
        XCTAssertEqual(returns[1].dailyReturn, 110.0 / 105.0 - 1, accuracy: 0.000001)
        XCTAssertEqual(returns[1].startingValueGBP, 105, accuracy: 0.000001)
    }

    func testDailyReturnsSkipsMissingTradingDayValuation() {
        let start = UTCDateBoundary.startOfDay(
            for: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let dayOne = start.addingTimeInterval(86_400)
        let dayTwo = start.addingTimeInterval(172_800)
        let dayThree = start.addingTimeInterval(259_200)
        let points = [
            PortfolioRiskValuePoint(date: start, valueGBP: 100),
            PortfolioRiskValuePoint(date: dayTwo, valueGBP: 120),
            PortfolioRiskValuePoint(date: dayThree, valueGBP: 130)
        ]

        let returns = calculator.dailyReturns(
            from: points,
            tradingDates: [start, dayOne, dayTwo, dayThree]
        )

        XCTAssertEqual(returns.count, 1)
        XCTAssertEqual(returns[0].date, dayThree)
        XCTAssertEqual(returns[0].dailyReturn, 130.0 / 120.0 - 1, accuracy: 0.000001)
    }

    func testMetricsCalculateAnnualisedVolatilityAndDrawdown() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let calendar = utcCalendar
        let values = [0.10, -0.20, 0.05] + Array(repeating: 0.0, count: 17)
        let returns = values.enumerated().map { index, value in
            PortfolioRiskReturnObservation(
                date: calendar.date(byAdding: .day, value: index + 1, to: start)!,
                dailyReturn: value,
                startingValueGBP: 100
            )
        }

        let metrics = try XCTUnwrap(calculator.calculate(returns: returns))
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0.0) { $0 + pow($1 - mean, 2) }
            / Double(values.count - 1)
        let expectedVolatility = sqrt(variance) * sqrt(252) * 100

        XCTAssertEqual(metrics.maximumDrawdownPercent, -20, accuracy: 0.000001)
        XCTAssertEqual(metrics.currentDrawdownPercent, -16, accuracy: 0.000001)
        XCTAssertEqual(metrics.observationCount, 20)
        XCTAssertEqual(metrics.annualisedVolatilityPercent, expectedVolatility, accuracy: 0.000001)
    }

    func testDrawdownResetsWhenPortfolioRecoversToANewPeak() throws {
        let returns = ([0.10, -0.20, 0.30] + Array(repeating: 0.0, count: 17))
            .enumerated()
            .map { index, value in
                PortfolioRiskReturnObservation(
                    date: Date(timeIntervalSince1970: 1_700_000_000 + Double(index * 86_400)),
                    dailyReturn: value,
                    startingValueGBP: 100
                )
            }

        let metrics = try XCTUnwrap(calculator.calculate(returns: returns))
        XCTAssertEqual(metrics.maximumDrawdownPercent, -20, accuracy: 0.000001)
        XCTAssertEqual(metrics.currentDrawdownPercent, 0, accuracy: 0.000001)
        XCTAssertEqual(metrics.drawdownSeries.last?.percentage ?? -1, 0, accuracy: 0.000001)
    }

    func testMetricsRequireTwentyReturnObservations() {
        let returns = (0..<19).map { index in
            PortfolioRiskReturnObservation(
                date: Date(timeIntervalSince1970: 1_700_000_000 + Double(index * 86_400)),
                dailyReturn: 0.01,
                startingValueGBP: 100
            )
        }

        XCTAssertNil(calculator.calculate(returns: returns))
    }

    func testFlatReturnsHaveZeroVolatilityAndDrawdown() throws {
        let returns = (0..<20).map { index in
            PortfolioRiskReturnObservation(
                date: Date(timeIntervalSince1970: 1_700_000_000 + Double(index * 86_400)),
                dailyReturn: 0,
                startingValueGBP: 100
            )
        }

        let metrics = try XCTUnwrap(calculator.calculate(returns: returns))
        XCTAssertEqual(metrics.annualisedVolatilityPercent, 0, accuracy: 0.000001)
        XCTAssertEqual(metrics.maximumDrawdownPercent, 0, accuracy: 0.000001)
        XCTAssertEqual(metrics.currentDrawdownPercent, 0, accuracy: 0.000001)
    }

    func testDailyReturnsCollapseDuplicateUTCDateToLatestSnapshot() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let day = UTCDateBoundary.startOfDay(for: start)
        let nextDay = day.addingTimeInterval(86_400)
        let points = [
            PortfolioRiskValuePoint(date: day.addingTimeInterval(3_600), valueGBP: 100),
            PortfolioRiskValuePoint(date: day.addingTimeInterval(7_200), valueGBP: 110),
            PortfolioRiskValuePoint(date: nextDay, valueGBP: 121)
        ]

        let returns = calculator.dailyReturns(
            from: points,
            tradingDates: [day, nextDay]
        )

        XCTAssertEqual(returns.count, 1)
        XCTAssertEqual(returns[0].dailyReturn, 0.1, accuracy: 0.000001)
    }

    func testWeekendSnapshotIsIgnoredBetweenFridayAndMonday() {
        let friday = UTCDateBoundary.startOfDay(
            for: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let saturday = friday.addingTimeInterval(86_400)
        let monday = friday.addingTimeInterval(3 * 86_400)
        let points = [
            PortfolioRiskValuePoint(date: friday, valueGBP: 100),
            PortfolioRiskValuePoint(date: saturday, valueGBP: 999),
            PortfolioRiskValuePoint(date: monday, valueGBP: 105)
        ]

        let returns = calculator.dailyReturns(
            from: points,
            tradingDates: [friday, monday]
        )

        XCTAssertEqual(returns.count, 1)
        XCTAssertEqual(returns[0].dailyReturn, 0.05, accuracy: 0.000001)
    }

    func testRiskPeriodAllHasNoStartDateAndMonthSubtractionUsesUTC() {
        let asOf = Date(timeIntervalSince1970: 1_685_520_000) // 31 May 2023 UTC
        XCTAssertNil(PortfolioRiskPeriod.all.startDate(asOf: asOf))

        let expected = utcCalendar.date(
            from: DateComponents(year: 2023, month: 2, day: 28, hour: 8)
        )
        let actual = PortfolioRiskPeriod.threeMonths.startDate(asOf: asOf)
        XCTAssertEqual(actual, expected)
    }

    func testConcentrationClampsNegativeCashAndMergesCountryCase() {
        let holdings = [
            PortfolioRiskHoldingExposure(
                stockID: UUID(), symbol: "AAA", companyName: "Alpha",
                countryCode: "us", assetType: "stock", valueGBP: 60
            ),
            PortfolioRiskHoldingExposure(
                stockID: UUID(), symbol: "BBB", companyName: "Beta",
                countryCode: "US", assetType: "stock", valueGBP: 40
            ),
            PortfolioRiskHoldingExposure(
                stockID: UUID(), symbol: "ZERO", companyName: "Zero",
                countryCode: "GB", assetType: "stock", valueGBP: 0
            ),
            PortfolioRiskHoldingExposure(
                stockID: UUID(), symbol: "NEG", companyName: "Negative",
                countryCode: "GB", assetType: "stock", valueGBP: -10
            )
        ]

        let result = concentrationCalculator.calculate(
            holdings: holdings,
            cashGBP: -25,
            unpricedHoldingCount: 0,
            stalePriceCount: 0
        )

        XCTAssertEqual(result.totalValueGBP, 100)
        XCTAssertEqual(result.cashGBP, 0)
        XCTAssertEqual(result.holdings.count, 2)
        XCTAssertEqual(result.countryAllocations.count, 1)
        XCTAssertEqual(result.countryAllocations[0].label, "US")
        XCTAssertEqual(result.countryAllocations[0].weightPercent, 100, accuracy: 0.000001)
    }

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func testConcentrationIncludesCashInDenominatorAndGroupsCountries() {
        let holdings = [
            PortfolioRiskHoldingExposure(
                stockID: UUID(),
                symbol: "AAA",
                companyName: "Alpha",
                countryCode: "US",
                assetType: "stock",
                valueGBP: 60
            ),
            PortfolioRiskHoldingExposure(
                stockID: UUID(),
                symbol: "BBB",
                companyName: "Beta",
                countryCode: "US",
                assetType: "etf",
                valueGBP: 30
            )
        ]

        let result = concentrationCalculator.calculate(
            holdings: holdings,
            cashGBP: 10,
            unpricedHoldingCount: 0,
            stalePriceCount: 0
        )

        XCTAssertEqual(result.totalValueGBP, 100)
        XCTAssertEqual(result.largestHoldingPercent, 60, accuracy: 0.000001)
        XCTAssertEqual(result.topFiveHoldingsPercent, 90, accuracy: 0.000001)
        XCTAssertEqual(result.holdings[0].weightPercent, 60, accuracy: 0.000001)
        XCTAssertEqual(result.countryAllocations.count, 1)
        XCTAssertEqual(result.countryAllocations[0].weightPercent, 90, accuracy: 0.000001)
    }

    func testConcentrationFlagsUnpricedHoldings() {
        let result = concentrationCalculator.calculate(
            holdings: [],
            cashGBP: 100,
            unpricedHoldingCount: 2,
            stalePriceCount: 1
        )

        XCTAssertTrue(result.hasIncompleteValuation)
        XCTAssertEqual(result.unpricedHoldingCount, 2)
        XCTAssertEqual(result.stalePriceCount, 1)
    }
}
