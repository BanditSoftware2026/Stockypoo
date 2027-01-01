import XCTest
import CoreData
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
            for: Date(timeIntervalSince1970: 1_700_179_200) // Friday 17 November 2023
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

    func testDailyReturnsSelectsLatestDuplicateWhenInputIsDescending() {
        let day = UTCDateBoundary.startOfDay(
            for: Date(timeIntervalSince1970: 1_700_179_200)
        )
        let nextDay = day.addingTimeInterval(86_400)
        let points = [
            PortfolioRiskValuePoint(date: nextDay, valueGBP: 121),
            PortfolioRiskValuePoint(date: day.addingTimeInterval(7_200), valueGBP: 110),
            PortfolioRiskValuePoint(date: day.addingTimeInterval(3_600), valueGBP: 100)
        ]

        let returns = calculator.dailyReturns(
            from: points,
            tradingDates: [day, nextDay]
        )

        XCTAssertEqual(returns.count, 1)
        XCTAssertEqual(returns[0].dailyReturn, 0.1, accuracy: 0.000001)
    }

    func testDrawdownIncludesValuationMovementAcrossMissingTradingDays() throws {
        let start = UTCDateBoundary.startOfDay(
            for: Date(timeIntervalSince1970: 1_700_179_200)
        )
        let returns = (0..<20).map { index in
            PortfolioRiskReturnObservation(
                date: start.addingTimeInterval(Double((index + 1) * 86_400)),
                dailyReturn: 0,
                startingValueGBP: 100
            )
        }
        let valuationPoints = [
            PortfolioRiskValuePoint(date: start, valueGBP: 100),
            PortfolioRiskValuePoint(date: start.addingTimeInterval(3 * 86_400), valueGBP: 90)
        ]

        let metrics = try XCTUnwrap(
            calculator.calculate(returns: returns, valuationPoints: valuationPoints)
        )

        XCTAssertEqual(metrics.maximumDrawdownPercent, -10, accuracy: 0.000001)
        XCTAssertEqual(metrics.currentDrawdownPercent, -10, accuracy: 0.000001)
        XCTAssertEqual(metrics.drawdownSeries.last?.percentage ?? 0, -10, accuracy: 0.000001)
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


final class PortfolioRiskAnalysisServiceTests: XCTestCase {

    func testSelectedPortfolioExcludesOtherAndArchivedPortfolios() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let date = utcDate(2026, 12, 18)

        let selected = makePortfolio(in: context, name: "Selected")
        selected.cashBalanceGBP = 25
        let other = makePortfolio(in: context, name: "Other")
        let archived = makePortfolio(in: context, name: "Archived")
        archived.isArchived = true

        let selectedStock = makeStock(in: context, symbol: "SEL")
        let otherStock = makeStock(in: context, symbol: "OTH")
        let archivedStock = makeStock(in: context, symbol: "ARC")
        makeHolding(in: context, portfolio: selected, stock: selectedStock, quantity: 2)
        makeHolding(in: context, portfolio: other, stock: otherStock, quantity: 10)
        makeHolding(in: context, portfolio: archived, stock: archivedStock, quantity: 20)
        makePrice(in: context, stock: selectedStock, date: date, close: 10)
        makePrice(in: context, stock: otherStock, date: date, close: 10)
        makePrice(in: context, stock: archivedStock, date: date, close: 10)

        let report = try PortfolioRiskAnalysisService().analyse(
            portfolios: [selected, other, archived],
            selectedPortfolioID: selected.id,
            period: .all,
            asOf: date,
            in: context
        )

        XCTAssertEqual(report.includedPortfolioCount, 1)
        XCTAssertEqual(report.concentration.holdings.map(\.symbol), ["SEL"])
        XCTAssertEqual(report.concentration.totalValueGBP, 45)
        XCTAssertEqual(report.concentration.cashGBP, 25)
    }

    func testCombinedAnalysisMergesSameStockAcrossActivePortfoliosAndExcludesArchived() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let date = utcDate(2026, 12, 18)

        let first = makePortfolio(in: context, name: "First")
        first.cashBalanceGBP = 10
        let second = makePortfolio(in: context, name: "Second")
        second.cashBalanceGBP = 20
        let archived = makePortfolio(in: context, name: "Archived")
        archived.isArchived = true

        let sharedStock = makeStock(in: context, symbol: "SHR")
        let archivedStock = makeStock(in: context, symbol: "ARC")
        makeHolding(in: context, portfolio: first, stock: sharedStock, quantity: 2)
        makeHolding(in: context, portfolio: second, stock: sharedStock, quantity: 3)
        makeHolding(in: context, portfolio: archived, stock: archivedStock, quantity: 50)
        makePrice(in: context, stock: sharedStock, date: date, close: 10)
        makePrice(in: context, stock: archivedStock, date: date, close: 10)

        let report = try PortfolioRiskAnalysisService().analyse(
            portfolios: [first, second, archived],
            selectedPortfolioID: nil,
            period: .all,
            asOf: date,
            in: context
        )

        XCTAssertEqual(report.includedPortfolioCount, 2)
        XCTAssertEqual(report.concentration.holdings.count, 1)
        XCTAssertEqual(report.concentration.holdings.first?.symbol, "SHR")
        XCTAssertEqual(report.concentration.holdings.first?.valueGBP, 50)
        XCTAssertEqual(report.concentration.cashGBP, 30)
        XCTAssertEqual(report.concentration.totalValueGBP, 80)
    }

    func testCombinedMetricsUseWeightedReturnsAndDropDatesMissingAnActivePortfolio() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let dates = (0..<23).map { index in
            utcDate(2026, 11, 28).addingTimeInterval(Double(index * 86_400))
        }
        let first = makePortfolio(in: context, name: "First")
        first.startDate = dates[0]
        let second = makePortfolio(in: context, name: "Second")
        second.startDate = dates[0]

        let stock = makeStock(in: context, symbol: "RISK")
        makeHolding(in: context, portfolio: first, stock: stock, quantity: 1)
        makeHolding(in: context, portfolio: second, stock: stock, quantity: 1)

        for (index, date) in dates.enumerated() {
            makePrice(in: context, stock: stock, date: date, close: 10)
            makeSnapshot(
                in: context,
                portfolio: first,
                date: date,
                value: index == 0 ? 100 : 110
            )
            makeSnapshot(in: context, portfolio: second, date: date, value: 300)
        }
        // One portfolio has no complete valuation on this trading date.
        let missingDate = dates[10]
        let missingSnapshotRequest: NSFetchRequest<PortfolioPerformanceSnapshot> = PortfolioPerformanceSnapshot.fetchRequest()
        missingSnapshotRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND snapshotDate == %@",
            first,
            missingDate as NSDate
        )
        for snapshot in try context.fetch(missingSnapshotRequest) {
            context.delete(snapshot)
        }

        let report = try PortfolioRiskAnalysisService().analyse(
            portfolios: [first, second],
            selectedPortfolioID: nil,
            period: .all,
            asOf: dates[22],
            in: context
        )

        XCTAssertEqual(report.returnObservationCount, 20)
        let metrics = try XCTUnwrap(report.metrics)
        let expectedReturns = [0.025] + Array(repeating: 0.0, count: 19)
        let mean = expectedReturns.reduce(0, +) / Double(expectedReturns.count)
        let variance = expectedReturns.reduce(0.0) {
            $0 + pow($1 - mean, 2)
        } / Double(expectedReturns.count - 1)
        XCTAssertEqual(
            metrics.annualisedVolatilityPercent,
            sqrt(variance) * sqrt(252) * 100,
            accuracy: 0.000001
        )
    }

    func testCombinedAnalysisGatesPortfolioUntilItsInceptionDate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let dates = (0..<21).map { index in
            utcDate(2026, 11, 28).addingTimeInterval(Double(index * 86_400))
        }
        let first = makePortfolio(in: context, name: "Established")
        first.startDate = dates[0]
        let later = makePortfolio(in: context, name: "New")
        later.startDate = dates[10]
        let stock = makeStock(in: context, symbol: "GATE")
        makeHolding(in: context, portfolio: first, stock: stock, quantity: 1)
        makeHolding(in: context, portfolio: later, stock: stock, quantity: 1)

        for (index, date) in dates.enumerated() {
            makePrice(in: context, stock: stock, date: date, close: 10)
            makeSnapshot(in: context, portfolio: first, date: date, value: 100)
            if index >= 10 {
                makeSnapshot(in: context, portfolio: later, date: date, value: 100)
            }
        }

        let report = try PortfolioRiskAnalysisService().analyse(
            portfolios: [first, later],
            selectedPortfolioID: nil,
            period: .all,
            asOf: dates[20],
            in: context
        )

        // The established portfolio contributes the first ten returns alone;
        // the later portfolio joins only after it has an opening baseline.
        XCTAssertEqual(report.returnObservationCount, 20)
    }

    func testInceptionDayUsesPortfolioLocalCalendarDateForBothMergePaths() throws {
        let persistence = PersistenceController(inMemory: true)
        let portfolio = makePortfolio(in: persistence.container.viewContext)
        var londonCalendar = Calendar(identifier: .gregorian)
        londonCalendar.timeZone = TimeZone(identifier: "Europe/London")!
        let localMidnight = londonCalendar.date(
            from: DateComponents(year: 2026, month: 7, day: 1)
        )!
        portfolio.startDate = localMidnight

        let expected = utcDate(2026, 7, 1)
        XCTAssertEqual(
            PortfolioRiskInceptionDay.inceptionDay(
                for: portfolio,
                localCalendar: londonCalendar
            ),
            expected
        )
        XCTAssertEqual(
            londonCalendar.component(.hour, from: localMidnight),
            0
        )
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(utcCalendar.component(.day, from: localMidnight), 30)
        XCTAssertEqual(utcCalendar.component(.hour, from: localMidnight), 23)
    }

    func testOneMonthCanRemainBelowTwentyReturnsWithWeekdayOnlyHistory() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let asOf = utcDate(2027, 1, 18)
        let dates = weekdayDates(starting: utcDate(2026, 12, 18), count: 19)
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = dates[0]
        let stock = makeStock(in: context, symbol: "SHORT")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 1)

        for date in dates {
            makePrice(in: context, stock: stock, date: date, close: 10)
            makeSnapshot(in: context, portfolio: portfolio, date: date, value: 100)
        }

        let report = try PortfolioRiskAnalysisService().analyse(
            portfolios: [portfolio],
            selectedPortfolioID: portfolio.id,
            period: .oneMonth,
            asOf: asOf,
            in: context
        )

        XCTAssertEqual(report.returnObservationCount, 18)
        XCTAssertNil(report.metrics)
    }

    func testPeriodLimitedTradeFetchExcludesStockSoldBeforePeriod() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let asOf = utcDate(2026, 12, 18)
        let dates = weekdayDates(starting: utcDate(2026, 11, 18), count: 21)
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = utcDate(2026, 10, 1)

        let currentStock = makeStock(in: context, symbol: "CURRENT")
        let soldStock = makeStock(in: context, symbol: "SOLD")
        makeHolding(in: context, portfolio: portfolio, stock: currentStock, quantity: 1)

        _ = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: soldStock,
            tradeType: .sell,
            quantity: 1,
            pricePerShare: 10,
            tradeCurrencyCode: "GBP",
            exchangeRateToGBP: 1,
            executedAt: dates[0].addingTimeInterval(-86_400),
            marketPriceAsOf: dates[0].addingTimeInterval(-86_400)
        )

        for date in dates {
            makePrice(in: context, stock: currentStock, date: date, close: 10)
            makeSnapshot(in: context, portfolio: portfolio, date: date, value: 100)
            let weekday = utcCalendar.component(.weekday, from: date)
            if weekday == 2 {
                let sunday = date.addingTimeInterval(-86_400)
                makePrice(in: context, stock: soldStock, date: sunday, close: 10)
            }
        }

        let report = try PortfolioRiskAnalysisService().analyse(
            portfolios: [portfolio],
            selectedPortfolioID: portfolio.id,
            period: .oneMonth,
            asOf: asOf,
            in: context
        )

        XCTAssertEqual(report.returnObservationCount, 20)
        XCTAssertEqual(report.metrics?.observationCount, 20)
    }

    func testOneMonthAnalysisExcludesOlderSnapshotsAndIncompleteDuplicates() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let asOf = utcDate(2026, 12, 18)
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = utcDate(2026, 10, 1)
        let stock = makeStock(in: context, symbol: "PERIOD")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 1)

        // Model actual weekday-only market history, not weekend price bars.
        let dates = weekdayDates(starting: utcDate(2026, 11, 18), count: 21)
      
        for date in dates {
            makePrice(in: context, stock: stock, date: date, close: 10)
            makeSnapshot(in: context, portfolio: portfolio, date: date, value: 100)
        }
        makePrice(
            in: context,
            stock: stock,
            date: utcDate(2026, 10, 1),
            close: 10
        )
        makeSnapshot(
            in: context,
            portfolio: portfolio,
            date: utcDate(2026, 10, 1),
            value: 500
        )
        let duplicateDay = dates[10]
        let completeDuplicate = PortfolioPerformanceSnapshot(context: context)
        completeDuplicate.id = UUID()
        completeDuplicate.portfolio = portfolio
        completeDuplicate.snapshotDate = duplicateDay.addingTimeInterval(43_200)
        completeDuplicate.createdAt = completeDuplicate.snapshotDate
        completeDuplicate.totalPortfolioValueGBP = 100
        completeDuplicate.isValuationComplete = true

        let incompleteDuplicate = PortfolioPerformanceSnapshot(context: context)
        incompleteDuplicate.id = UUID()
        incompleteDuplicate.portfolio = portfolio
        incompleteDuplicate.snapshotDate = duplicateDay.addingTimeInterval(64_800)
        incompleteDuplicate.createdAt = incompleteDuplicate.snapshotDate
        incompleteDuplicate.totalPortfolioValueGBP = 900
        incompleteDuplicate.isValuationComplete = false

        let periodStart = PortfolioRiskPeriod.oneMonth.startDate(asOf: asOf)!
        let lookbackDate = periodStart.addingTimeInterval(-3 * 86_400)
        makePrice(in: context, stock: stock, date: lookbackDate, close: 10)
        makeSnapshot(
            in: context,
            portfolio: portfolio,
            date: lookbackDate,
            value: 500
        )

        let report = try PortfolioRiskAnalysisService().analyse(
            portfolios: [portfolio],
            selectedPortfolioID: portfolio.id,
            period: .oneMonth,
            asOf: asOf,
            in: context
        )

        XCTAssertEqual(report.returnObservationCount, 20)
        XCTAssertEqual(report.metrics?.observationCount, 20)
        XCTAssertEqual(report.metrics?.drawdownSeries.count, 21)
        XCTAssertEqual(report.metrics?.maximumDrawdownPercent ?? 0, 0, accuracy: 0.000001)
    }

    func testSoldStockPriceHistoryStillProvidesTradingDatesForAllCashPortfolio() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let dates = (0..<21).map { index in
            utcDate(2026, 11, 28).addingTimeInterval(Double(index * 86_400))
        }
        let portfolio = makePortfolio(in: context, name: "All cash")
        portfolio.startDate = dates[0]
        portfolio.cashBalanceGBP = 1_000
        let soldStock = makeStock(in: context, symbol: "SOLD")

        _ = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: soldStock,
            tradeType: .buy,
            quantity: 10,
            pricePerShare: 10,
            tradeCurrencyCode: "GBP",
            exchangeRateToGBP: 1,
            executedAt: dates[0],
            marketPriceAsOf: dates[0]
        )
        _ = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: soldStock,
            tradeType: .sell,
            quantity: 10,
            pricePerShare: 10,
            tradeCurrencyCode: "GBP",
            exchangeRateToGBP: 1,
            executedAt: dates[1],
            marketPriceAsOf: dates[1]
        )

        for date in dates {
            makePrice(in: context, stock: soldStock, date: date, close: 10)
            makeSnapshot(
                in: context,
                portfolio: portfolio,
                date: date == dates[0]
                    ? date.addingTimeInterval(17 * 3_600)
                    : date,
                value: 1_000
            )
        }

        let report = try PortfolioRiskAnalysisService().analyse(
            portfolios: [portfolio],
            selectedPortfolioID: portfolio.id,
            period: .all,
            asOf: dates[20],
            in: context
        )

        XCTAssertEqual(report.returnObservationCount, 20)
        XCTAssertEqual(report.metrics?.observationCount, 20)
    }

    func testMixedPortfolioLeavesOutCryptoWeekends() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        // Five full weeks from Monday 30 November 2026.
        let dates = (0..<35).map { utcDate(2026, 11, 30).addingTimeInterval(Double($0 * 86_400)) }
        let weekdays = Set(weekdayDates(starting: dates[0], count: 25))
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = dates[0]
        let share = makeStock(in: context, symbol: "SHARE")
        let coin = makeStock(in: context, symbol: "COIN")
        coin.assetType = .crypto
        makeHolding(in: context, portfolio: portfolio, stock: share, quantity: 1)
        makeHolding(in: context, portfolio: portfolio, stock: coin, quantity: 1)

        for date in dates {
            if weekdays.contains(date) {
                makePrice(in: context, stock: share, date: date, close: 10)
            }
            makePrice(in: context, stock: coin, date: date, close: 10)
            makeSnapshot(in: context, portfolio: portfolio, date: date, value: 100)
        }

        let report = try PortfolioRiskAnalysisService().analyse(
            portfolios: [portfolio],
            selectedPortfolioID: portfolio.id,
            period: .all,
            asOf: dates[34],
            in: context
        )

        XCTAssertEqual(report.returnObservationCount, 24)
    }

    func testCryptoOnlyPortfolioAnnualisesOverEveryDay() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let dates = (0..<21).map { utcDate(2026, 11, 28).addingTimeInterval(Double($0 * 86_400)) }
        let values: [Decimal] = (0..<21).map { $0.isMultiple(of: 2) ? 100 : 110 }
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = dates[0]
        let coin = makeStock(in: context, symbol: "COIN")
        coin.assetType = .crypto
        makeHolding(in: context, portfolio: portfolio, stock: coin, quantity: 1)

        for (date, value) in zip(dates, values) {
            makePrice(in: context, stock: coin, date: date, close: 10)
            makeSnapshot(in: context, portfolio: portfolio, date: date, value: value)
        }

        let report = try PortfolioRiskAnalysisService().analyse(
            portfolios: [portfolio],
            selectedPortfolioID: portfolio.id,
            period: .all,
            asOf: dates[20],
            in: context
        )

        // Ten rises of 10% and ten matching falls.
        let returns = Array(repeating: 0.1, count: 10) + Array(repeating: 100.0 / 110.0 - 1, count: 10)
        let mean = returns.reduce(0, +) / 20
        let variance = returns.reduce(0.0) { $0 + pow($1 - mean, 2) } / 19
        XCTAssertEqual(report.returnObservationCount, 20)
        XCTAssertEqual(
            try XCTUnwrap(report.metrics).annualisedVolatilityPercent,
            sqrt(variance) * sqrt(365) * 100,
            accuracy: 0.000001
        )
    }

    func testAnalyseAsyncMatchesSynchronousAnalysis() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let date = utcDate(2026, 12, 18)
        let portfolio = makePortfolio(in: context, name: "Async parity")
        portfolio.cashBalanceGBP = 250
        let dates = (0..<21).map { index in
            utcDate(2026, 11, 28).addingTimeInterval(Double(index * 86_400))
        }
        portfolio.startDate = dates[0]
        let stock = makeStock(in: context, symbol: "ASYNC")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 1)
        for date in dates {
            makePrice(in: context, stock: stock, date: date, close: 10)
            makeSnapshot(in: context, portfolio: portfolio, date: date, value: 1_000)
        }
        try context.save()

        let service = PortfolioRiskAnalysisService()
        let synchronousReport = try service.analyse(
            portfolios: [portfolio],
            selectedPortfolioID: portfolio.id,
            period: .sixMonths,
            asOf: date,
            in: context
        )
        let asynchronousReport = try await service.analyseAsync(
            portfolioObjectIDs: [portfolio.objectID],
            selectedPortfolioID: portfolio.id,
            period: .sixMonths,
            asOf: date,
            persistentStoreCoordinator: persistence.container.persistentStoreCoordinator
        )

        XCTAssertEqual(asynchronousReport.includedPortfolioCount, synchronousReport.includedPortfolioCount)
        XCTAssertEqual(asynchronousReport.returnObservationCount, synchronousReport.returnObservationCount)
        XCTAssertEqual(asynchronousReport.concentration.totalValueGBP, synchronousReport.concentration.totalValueGBP)
        XCTAssertEqual(asynchronousReport.selectedPortfolioID, synchronousReport.selectedPortfolioID)
        XCTAssertEqual(asynchronousReport.period, synchronousReport.period)
        let synchronousMetrics = try XCTUnwrap(synchronousReport.metrics)
        let asynchronousMetrics = try XCTUnwrap(asynchronousReport.metrics)
        XCTAssertEqual(asynchronousMetrics.observationCount, synchronousMetrics.observationCount)
        XCTAssertEqual(
            asynchronousMetrics.annualisedVolatilityPercent,
            synchronousMetrics.annualisedVolatilityPercent,
            accuracy: 0.000001
        )
        XCTAssertEqual(
            asynchronousMetrics.maximumDrawdownPercent,
            synchronousMetrics.maximumDrawdownPercent,
            accuracy: 0.000001
        )
        XCTAssertEqual(
            asynchronousMetrics.currentDrawdownPercent,
            synchronousMetrics.currentDrawdownPercent,
            accuracy: 0.000001
        )
    }

    func testMissingMarketPriceIsReportedAsIncompleteValuation() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let date = utcDate(2026, 12, 18)
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "NOPRICE")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 2)

        let report = try PortfolioRiskAnalysisService().analyse(
            portfolios: [portfolio],
            selectedPortfolioID: portfolio.id,
            period: .all,
            asOf: date,
            in: context
        )

        XCTAssertTrue(report.concentration.hasIncompleteValuation)
        XCTAssertEqual(report.concentration.unpricedHoldingCount, 1)
        XCTAssertTrue(report.concentration.holdings.isEmpty)
        XCTAssertEqual(report.includedPortfolioCount, 1)
    }

    private func makePortfolio(
        in context: NSManagedObjectContext,
        name: String = "Test"
    ) -> Portfolio {
        Portfolio(context: context, name: name, startingCapitalGBP: 1_000)
    }

    private func makeStock(
        in context: NSManagedObjectContext,
        symbol: String
    ) -> Stock {
        Stock(
            context: context,
            symbol: symbol,
            companyName: "\(symbol) Limited",
            exchangeCode: "LSE",
            countryCode: "GB",
            currencyCode: "GBP"
        )
    }

    private func makeHolding(
        in context: NSManagedObjectContext,
        portfolio: Portfolio,
        stock: Stock,
        quantity: Decimal
    ) {
        _ = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: quantity,
            averageCostPerShareGBP: 5,
            openingBalanceAsOf: utcDate(2026, 12, 1)
        )
    }

    private func makeSnapshot(
        in context: NSManagedObjectContext,
        portfolio: Portfolio,
        date: Date,
        value: Decimal
    ) {
        let snapshot = PortfolioPerformanceSnapshot(context: context)
        snapshot.id = UUID()
        snapshot.portfolio = portfolio
        snapshot.snapshotDate = date
        snapshot.createdAt = date
        snapshot.totalPortfolioValueGBP = NSDecimalNumber(decimal: value)
        snapshot.isValuationComplete = true
    }

    private func makePrice(
        in context: NSManagedObjectContext,
        stock: Stock,
        date: Date,
        close: Decimal
    ) {
        _ = DailyPriceBar(
            context: context,
            stock: stock,
            tradingDate: date,
            openPrice: close,
            highPrice: close,
            lowPrice: close,
            closePrice: close,
            currencyCode: "GBP",
            sourceIdentifier: "risk-service-test"
        )
    }

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func weekdayDates(starting start: Date, count: Int) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var dates: [Date] = []
        var date = start
        while dates.count < count {
            let weekday = calendar.component(.weekday, from: date)
            if (2...6).contains(weekday) {
                dates.append(date)
            }
            date = calendar.date(byAdding: .day, value: 1, to: date)!
        }
        return dates
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}


final class PortfolioCorrelationCalculatorTests: XCTestCase {

    func testPerfectPositiveCorrelationUsesAlignedDates() {
        let dates = (0..<25).map { Date(timeIntervalSince1970: Double($0) * 86_400) }
        let first = Dictionary(uniqueKeysWithValues: dates.map { ($0, Double(dates.firstIndex(of: $0)!)) })
        let second = Dictionary(uniqueKeysWithValues: dates.map { ($0, Double(dates.firstIndex(of: $0)!) * 3 + 7) })

        let result = PortfolioCorrelationCalculator.coefficient(
            first: first,
            second: second
        )

        XCTAssertEqual(result.value ?? 0, 1, accuracy: 0.000_001)
        XCTAssertEqual(result.count, 25)
    }

    func testCorrelationUsesOnlySharedTradingDates() {
        let first = [
            Date(timeIntervalSince1970: 1): 0.01,
            Date(timeIntervalSince1970: 2): 0.02,
            Date(timeIntervalSince1970: 3): -0.01
        ]
        let second = [
            Date(timeIntervalSince1970: 2): 0.04,
            Date(timeIntervalSince1970: 3): -0.02,
            Date(timeIntervalSince1970: 4): 0.01
        ]

        let result = PortfolioCorrelationCalculator.coefficient(
            first: first,
            second: second,
            minimumObservations: 2
        )

        XCTAssertEqual(result.count, 2)
        XCTAssertNotNil(result.value)
    }

    func testInsufficientAlignedObservationsReturnNil() {
        let dates = (0..<19).map { Date(timeIntervalSince1970: Double($0) * 86_400) }
        let series = Dictionary(uniqueKeysWithValues: dates.enumerated().map {
            ($0.element, Double($0.offset))
        })

        let result = PortfolioCorrelationCalculator.coefficient(
            first: series,
            second: series
        )

        XCTAssertNil(result.value)
        XCTAssertEqual(result.count, 19)
    }

    func testConstantSeriesHasUndefinedCorrelation() {
        let dates = (0..<25).map { Date(timeIntervalSince1970: Double($0) * 86_400) }
        let first = Dictionary(uniqueKeysWithValues: dates.map { ($0, 0.01) })
        let second = Dictionary(uniqueKeysWithValues: dates.map { ($0, 0.02) })

        let result = PortfolioCorrelationCalculator.coefficient(
            first: first,
            second: second
        )

        XCTAssertNil(result.value)
        XCTAssertEqual(result.count, 25)
    }

    func testPriceReturnsAreChronologicalAndIgnoreNonPositivePrices() {
        let dates = (0..<3).map { Date(timeIntervalSince1970: Double($0) * 86_400) }
        let prices = [
            dates[2]: Decimal(121),
            dates[0]: Decimal(100),
            dates[1]: Decimal(110),
            Date(timeIntervalSince1970: 4 * 86_400): Decimal.zero
        ]

        let returns = PortfolioCorrelationCalculator.returns(from: prices)

        XCTAssertEqual(returns[dates[1]] ?? 0, 0.1, accuracy: 0.000_001)
        XCTAssertEqual(returns[dates[2]] ?? 0, 0.1, accuracy: 0.000_001)
        XCTAssertNil(returns[Date(timeIntervalSince1970: 4 * 86_400)])
    }
}


extension PortfolioCorrelationCalculatorTests {

    func testPriceCorrelationUsesSharedDatesBeforeCalculatingReturns() {
        let dates = (0..<5).map { Date(timeIntervalSince1970: Double($0) * 86_400) }
        let first: [Date: Decimal] = [
            dates[0]: 100,
            dates[1]: 110,
            dates[2]: 121,
            dates[3]: 133.1,
            dates[4]: 146.41
        ]
        let second: [Date: Decimal] = [
            dates[0]: 200,
            dates[1]: 220,
            dates[3]: 266.2,
            dates[4]: 292.82
        ]

        let result = PortfolioCorrelationCalculator.coefficientFromPrices(
            first: first,
            second: second,
            minimumObservations: 3
        )

        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result.value ?? 0, 1, accuracy: 0.000_001)
    }
}


extension PortfolioCorrelationCalculatorTests {
    private func makeHolding(symbol: String, prices: [Date: Decimal]) -> PortfolioCorrelationHolding {
        PortfolioCorrelationHolding(stockID: UUID(), symbol: symbol, companyName: symbol,
            countryCode: "GB", sector: nil, marketValueGBP: 100, prices: prices)
    }
    private func risingPrices(days: Int) -> [Date: Decimal] {
        var prices: [Date: Decimal] = [:]
        for day in 0..<days {
            prices[Date(timeIntervalSince1970: Double(day) * 86_400)] = 100 + Decimal(day) + Decimal(day % 3)
        }
        return prices
    }
    func testMatrixDiagonalIsOneWhenHoldingHasEnoughReturns() {
        let holding = makeHolding(symbol: "AAA", prices: risingPrices(days: 30))
        let cells = PortfolioCorrelationCalculator.matrix(holdings: [holding])
        XCTAssertEqual(cells.count, 1)
        XCTAssertEqual(cells[0].coefficient ?? 0, 1, accuracy: 0.000_001)
        XCTAssertEqual(cells[0].observationCount, 29)
    }
    func testMatrixDiagonalIsNilWhenHoldingHasTooFewReturns() {
        let holding = makeHolding(symbol: "AAA", prices: risingPrices(days: 10))
        let cells = PortfolioCorrelationCalculator.matrix(holdings: [holding])
        XCTAssertNil(cells[0].coefficient)
        XCTAssertEqual(cells[0].observationCount, 9)
    }
    func testMatrixPairUsesSharedDatesAndDiagonalIsIndependentOfOtherHolding() {
        let first = makeHolding(symbol: "AAA", prices: risingPrices(days: 30))
        let second = makeHolding(symbol: "BBB", prices: risingPrices(days: 10))
        let cells = PortfolioCorrelationCalculator.matrix(holdings: [first, second])
        XCTAssertEqual(cells.count, 3)
        let pair = cells.first { $0.firstSymbol == "AAA" && $0.secondSymbol == "BBB" }
        XCTAssertNil(pair?.coefficient)
        let diagonal = cells.first { $0.firstSymbol == "AAA" && $0.secondSymbol == "AAA" }
        XCTAssertEqual(diagonal?.coefficient ?? 0, 1, accuracy: 0.000_001)
    }
}

final class PortfolioIndexBarDiagnosticsTests: XCTestCase {
    func testNoFetchedBarsExplainsMissingImport() {
        XCTAssertEqual(PortfolioIndexBarDiagnostics().unavailableReason,
            "No index prices have been imported for this period. Use the refresh button to import them.")
    }
    func testReturnTypeMismatchIsReported() {
        var d = PortfolioIndexBarDiagnostics(); d.fetched = 5; d.returnTypeMismatch = 5
        XCTAssertTrue(d.unavailableReason?.contains("return type") == true)
    }
    func testMissingExchangeRateIsReported() {
        var d = PortfolioIndexBarDiagnostics(); d.fetched = 5; d.missingExchangeRate = 5
        XCTAssertTrue(d.unavailableReason?.contains("Exchange rates") == true)
    }
    func testUsableBarsHaveNoReason() {
        var d = PortfolioIndexBarDiagnostics(); d.fetched = 5; d.usable = 5
        XCTAssertNil(d.unavailableReason)
    }
}


final class PortfolioHistoryCoverageTests: XCTestCase {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    func testHistoryStartingWithinToleranceIsNotTruncated() {
        let requested = utcDate(2025, 12, 20)
        let coverage = PortfolioHistoryCoverage.evaluate(
            requestedStart: requested,
            firstPriceDates: [utcDate(2025, 12, 22), utcDate(2025, 12, 24)]
        )
        XCTAssertFalse(coverage.isTruncated)
        XCTAssertNil(coverage.latestLateStart)
        XCTAssertEqual(coverage.holdingCount, 2)
    }

    func testHistoryStartingYearsLateIsTruncated() {
        let requested = utcDate(2023, 12, 20)
        let coverage = PortfolioHistoryCoverage.evaluate(
            requestedStart: requested,
            firstPriceDates: [utcDate(2025, 12, 22)]
        )
        XCTAssertTrue(coverage.isTruncated)
        XCTAssertEqual(coverage.lateHoldingCount, 1)
        XCTAssertEqual(coverage.latestLateStart, utcDate(2025, 12, 22))
    }

    func testOnlyLateHoldingsAreCountedAndLatestStartIsReported() {
        let requested = utcDate(2023, 12, 20)
        let coverage = PortfolioHistoryCoverage.evaluate(
            requestedStart: requested,
            firstPriceDates: [
                utcDate(2023, 12, 21),
                utcDate(2025, 1, 6),
                utcDate(2025, 12, 22)
            ]
        )
        XCTAssertEqual(coverage.holdingCount, 3)
        XCTAssertEqual(coverage.lateHoldingCount, 2)
        XCTAssertEqual(coverage.latestLateStart, utcDate(2025, 12, 22))
    }

    func testToleranceBoundaryIsInclusiveOfSevenDays() {
        let requested = utcDate(2025, 12, 1)
        XCTAssertFalse(
            PortfolioHistoryCoverage.evaluate(
                requestedStart: requested,
                firstPriceDates: [utcDate(2025, 12, 8)]
            ).isTruncated
        )
        XCTAssertTrue(
            PortfolioHistoryCoverage.evaluate(
                requestedStart: requested,
                firstPriceDates: [utcDate(2025, 12, 9)]
            ).isTruncated
        )
    }

    func testNoHoldingsIsNotTruncated() {
        let coverage = PortfolioHistoryCoverage.evaluate(
            requestedStart: utcDate(2025, 12, 1),
            firstPriceDates: []
        )
        XCTAssertFalse(coverage.isTruncated)
        XCTAssertEqual(coverage.holdingCount, 0)
    }
}


final class PortfolioDiversificationReportBuilderTests: XCTestCase {

    private let stockA = UUID()
    private let stockB = UUID()
    private let stockC = UUID()
    private let stockD = UUID()
    private let indexID = UUID()
    private let requestedStart = Date(timeIntervalSince1970: 0)

    private func input(
        heldStockIDs: Set<UUID>,
        stocks: [UUID: PortfolioDiversificationStockInfo],
        values: [UUID: Decimal],
        prices: [UUID: [Date: Decimal]] = [:],
        benchmarks: [PortfolioDiversificationBenchmarkInfo] = [],
        benchmarkPrices: [UUID: [Date: Decimal]] = [:],
        diagnostics: [UUID: PortfolioIndexBarDiagnostics] = [:]
    ) -> PortfolioDiversificationInput {
        PortfolioDiversificationInput(
            period: .oneYear,
            requestedStartDate: requestedStart,
            heldStockIDs: heldStockIDs,
            stocksByID: stocks,
            valueByStock: values,
            pricesByStock: prices,
            benchmarks: benchmarks,
            benchmarkPrices: benchmarkPrices,
            indexDiagnostics: diagnostics
        )
    }

    private func stock(
        _ symbol: String?,
        country: String? = nil,
        sector: String? = nil
    ) -> PortfolioDiversificationStockInfo {
        PortfolioDiversificationStockInfo(
            symbol: symbol,
            companyName: nil,
            countryCode: country,
            sector: sector
        )
    }

    private func risingPrices(days: Int) -> [Date: Decimal] {
        var prices: [Date: Decimal] = [:]
        for day in 0..<days {
            prices[Date(timeIntervalSince1970: Double(day) * 86_400)] = 100 + Decimal(day)
        }
        return prices
    }

    func testExposureCoverageAndOrdering() {
        let report = PortfolioDiversificationReportBuilder.build(from: input(
            heldStockIDs: [stockA, stockB, stockC, stockD],
            stocks: [
                stockA: stock("AAA", country: " gb ", sector: "Technology"),
                stockB: stock("BBB", country: nil, sector: nil),
                stockC: stock(nil, country: "US", sector: "Energy"),   // no symbol: dropped
                stockD: stock("DDD", country: "US")                    // held, no valuation
            ],
            values: [stockA: 300, stockB: 100, stockC: 50]
        ))

        XCTAssertEqual(report.holdings.map(\.symbol), ["AAA", "BBB"])
        XCTAssertEqual(report.holdings[0].countryCode, "GB")
        XCTAssertEqual(report.holdings[1].countryCode, "")
        XCTAssertEqual(report.totalMarketValueGBP, 400)
        XCTAssertEqual(report.pricedHoldingCount, 2)
        XCTAssertEqual(report.unpricedHoldingCount, 2)
        XCTAssertEqual(report.priceCoveragePercentage, 50, accuracy: 0.000_001)

        XCTAssertEqual(report.countryExposure.map(\.name), ["GB", "Unknown"])
        XCTAssertEqual(report.countryExposure.map(\.percentage), [75, 25])
        XCTAssertEqual(report.sectorExposure.map(\.name), ["Technology", "Unknown"])
        XCTAssertEqual(report.sectorExposure.map(\.valueGBP), [300, 100])

        XCTAssertEqual(report.period, .oneYear)
        XCTAssertEqual(report.requestedStartDate, requestedStart)
        XCTAssertEqual(report.minimumObservations, PortfolioCorrelationCalculator.minimumObservations)
    }

    func testEqualValuesSortBySymbolForStableOrder() {
        let report = PortfolioDiversificationReportBuilder.build(from: input(
            heldStockIDs: [stockA, stockB],
            stocks: [stockA: stock("ZZZ"), stockB: stock("AAA")],
            values: [stockA: 100, stockB: 100]
        ))

        XCTAssertEqual(report.holdings.map(\.symbol), ["AAA", "ZZZ"])
    }

    func testNothingValuedGivesEmptyExposureAndZeroCoverage() {
        let report = PortfolioDiversificationReportBuilder.build(from: input(
            heldStockIDs: [stockA, stockB],
            stocks: [stockA: stock("AAA"), stockB: stock("BBB")],
            values: [:]
        ))

        XCTAssertTrue(report.holdings.isEmpty)
        XCTAssertTrue(report.countryExposure.isEmpty)
        XCTAssertTrue(report.sectorExposure.isEmpty)
        XCTAssertEqual(report.unpricedHoldingCount, 2)
        XCTAssertEqual(report.priceCoveragePercentage, 0, accuracy: 0.000_001)
    }

    func testNoHeldStocksReportsFullCoverage() {
        let report = PortfolioDiversificationReportBuilder.build(from: input(
            heldStockIDs: [],
            stocks: [:],
            values: [:]
        ))

        XCTAssertEqual(report.priceCoveragePercentage, 100, accuracy: 0.000_001)
        XCTAssertEqual(report.unpricedHoldingCount, 0)
    }

    func testBenchmarkCorrelationUsesSharedPricesAndExplainsMissingIndex() {
        let emptyIndexID = UUID()
        var usableDiagnostics = PortfolioIndexBarDiagnostics()
        usableDiagnostics.fetched = 30
        usableDiagnostics.usable = 30
        let report = PortfolioDiversificationReportBuilder.build(from: input(
            heldStockIDs: [stockA],
            stocks: [stockA: stock("AAA")],
            values: [stockA: 100],
            prices: [stockA: risingPrices(days: 30)],
            benchmarks: [
                PortfolioDiversificationBenchmarkInfo(indexID: indexID, name: "World"),
                PortfolioDiversificationBenchmarkInfo(indexID: emptyIndexID, name: "Empty")
            ],
            benchmarkPrices: [indexID: risingPrices(days: 30)],
            diagnostics: [indexID: usableDiagnostics]
        ))

        XCTAssertEqual(report.benchmarkCorrelations.map(\.name), ["World", "Empty"])

        let world = report.benchmarkCorrelations[0]
        XCTAssertEqual(world.cells.count, 1)
        XCTAssertEqual(world.cells[0].coefficient ?? 0, 1, accuracy: 0.000_000_001)
        XCTAssertEqual(world.cells[0].observationCount, 29)
        XCTAssertEqual(world.cells[0].secondSymbol, "World")
        XCTAssertEqual(world.availablePriceCount, 30)
        XCTAssertNil(world.unavailableReason)

        let empty = report.benchmarkCorrelations[1]
        XCTAssertNil(empty.cells[0].coefficient)
        XCTAssertEqual(empty.cells[0].observationCount, 0)
        XCTAssertEqual(empty.availablePriceCount, 0)
        XCTAssertEqual(empty.unavailableReason, PortfolioIndexBarDiagnostics().unavailableReason)
    }
}
