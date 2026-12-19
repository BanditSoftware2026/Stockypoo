//
//  PortfolioRiskSeriesTests.swift
//  StockypooTests
//
//  Created by graeme carmichael on 19/12/2026.
//

import XCTest
@testable import Stockypoo

final class PortfolioRiskSeriesAggregatorTests: XCTestCase {

    // MARK: - Combined returns

    func testCombinedReturnsWeightByStartingValue() {
        let aggregator = PortfolioRiskSeriesAggregator(
            inceptionDays: [day(0), day(0)]
        )

        let combined = aggregator.combinedReturns(from: [
            [returnObservation(day: 1, dailyReturn: 0.10, startingValue: 100)],
            [returnObservation(day: 1, dailyReturn: 0.00, startingValue: 300)]
        ])

        XCTAssertEqual(combined.count, 1)
        XCTAssertEqual(combined[0].date, day(1))
        XCTAssertEqual(combined[0].dailyReturn, 0.025, accuracy: 0.000001)
        XCTAssertEqual(combined[0].startingValueGBP, 400, accuracy: 0.000001)
    }

    func testCombinedReturnsDropDayWhenAnEstablishedPortfolioIsMissing() {
        let aggregator = PortfolioRiskSeriesAggregator(
            inceptionDays: [day(0), day(0)]
        )

        let combined = aggregator.combinedReturns(from: [
            [
                returnObservation(day: 1, dailyReturn: 0.01, startingValue: 100),
                returnObservation(day: 2, dailyReturn: 0.02, startingValue: 100)
            ],
            [
                returnObservation(day: 2, dailyReturn: 0.04, startingValue: 100)
            ]
        ])

        XCTAssertEqual(combined.map(\.date), [day(2)])
        XCTAssertEqual(combined[0].dailyReturn, 0.03, accuracy: 0.000001)
    }

    func testCombinedReturnsExcludeNewPortfolioUntilItsInceptionDayHasPassed() {
        // The second portfolio is established from day 2, so it only counts
        // as expected from day 3 onwards.
        let aggregator = PortfolioRiskSeriesAggregator(
            inceptionDays: [day(0), day(2)]
        )

        let combined = aggregator.combinedReturns(from: [
            [
                returnObservation(day: 1, dailyReturn: 0.01, startingValue: 200),
                returnObservation(day: 2, dailyReturn: 0.01, startingValue: 200),
                returnObservation(day: 3, dailyReturn: 0.02, startingValue: 200)
            ],
            [
                returnObservation(day: 3, dailyReturn: 0.06, startingValue: 100)
            ]
        ])

        XCTAssertEqual(combined.map(\.date), [day(1), day(2), day(3)])
        XCTAssertEqual(combined[0].dailyReturn, 0.01, accuracy: 0.000001)
        XCTAssertEqual(combined[1].dailyReturn, 0.01, accuracy: 0.000001)
        // (0.02 * 200 + 0.06 * 100) / 300
        XCTAssertEqual(combined[2].dailyReturn, 10.0 / 300.0, accuracy: 0.000001)
        XCTAssertEqual(combined[2].startingValueGBP, 300, accuracy: 0.000001)
    }

    func testCombinedReturnsIgnoreObservationsBeforeAnyPortfolioIsEstablished() {
        let aggregator = PortfolioRiskSeriesAggregator(inceptionDays: [day(5)])

        let combined = aggregator.combinedReturns(from: [
            [returnObservation(day: 1, dailyReturn: 0.01, startingValue: 100)]
        ])

        XCTAssertTrue(combined.isEmpty)
    }

    func testCombinedReturnsMergeDifferentTimesOnTheSameUTCDay() {
        let aggregator = PortfolioRiskSeriesAggregator(
            inceptionDays: [day(0), day(0)]
        )
        let morning = PortfolioRiskReturnObservation(
            date: day(1).addingTimeInterval(3_600),
            dailyReturn: 0.10,
            startingValueGBP: 100
        )
        let evening = PortfolioRiskReturnObservation(
            date: day(1).addingTimeInterval(72_000),
            dailyReturn: 0.00,
            startingValueGBP: 100
        )

        let combined = aggregator.combinedReturns(from: [[morning], [evening]])

        XCTAssertEqual(combined.count, 1)
        XCTAssertEqual(combined[0].date, day(1))
        XCTAssertEqual(combined[0].dailyReturn, 0.05, accuracy: 0.000001)
    }

    func testCombinedReturnsSkipDaysWithZeroStartingValue() {
        let aggregator = PortfolioRiskSeriesAggregator(inceptionDays: [day(0)])

        let combined = aggregator.combinedReturns(from: [
            [returnObservation(day: 1, dailyReturn: 0.01, startingValue: 0)]
        ])

        XCTAssertTrue(combined.isEmpty)
    }

    func testCombinedReturnsAreSortedByDate() {
        let aggregator = PortfolioRiskSeriesAggregator(inceptionDays: [day(0)])

        let combined = aggregator.combinedReturns(from: [
            [
                returnObservation(day: 3, dailyReturn: 0.03, startingValue: 100),
                returnObservation(day: 1, dailyReturn: 0.01, startingValue: 100),
                returnObservation(day: 2, dailyReturn: 0.02, startingValue: 100)
            ]
        ])

        XCTAssertEqual(combined.map(\.date), [day(1), day(2), day(3)])
    }

    func testCombinedReturnsFromNoPortfoliosIsEmpty() {
        let aggregator = PortfolioRiskSeriesAggregator(inceptionDays: [])

        XCTAssertTrue(aggregator.combinedReturns(from: []).isEmpty)
    }

    // MARK: - Combined valuations

    func testCombinedValuationsSumPortfolioValuesPerDay() {
        let aggregator = PortfolioRiskSeriesAggregator(
            inceptionDays: [day(0), day(0)]
        )

        let combined = aggregator.combinedValuations(from: [
            [valuePoint(day: 1, value: 100), valuePoint(day: 2, value: 110)],
            [valuePoint(day: 1, value: 300), valuePoint(day: 2, value: 290)]
        ])

        XCTAssertEqual(combined.map(\.date), [day(1), day(2)])
        XCTAssertEqual(combined.map(\.valueGBP), [400, 400])
    }

    func testCombinedValuationsDropDayWhenAnEstablishedPortfolioIsMissing() {
        let aggregator = PortfolioRiskSeriesAggregator(
            inceptionDays: [day(0), day(0)]
        )

        let combined = aggregator.combinedValuations(from: [
            [valuePoint(day: 1, value: 100), valuePoint(day: 2, value: 100)],
            [valuePoint(day: 2, value: 300)]
        ])

        XCTAssertEqual(combined.map(\.date), [day(2)])
        XCTAssertEqual(combined[0].valueGBP, 400)
    }

    func testCombinedValuationsKeepEveryPortfolioWhenInputsHaveNoIdentifiers() {
        // Series are matched by position, so three portfolios all contribute.
        let aggregator = PortfolioRiskSeriesAggregator(
            inceptionDays: [day(0), day(0), day(0)]
        )

        let combined = aggregator.combinedValuations(from: [
            [valuePoint(day: 1, value: 10)],
            [valuePoint(day: 1, value: 20)],
            [valuePoint(day: 1, value: 30)]
        ])

        XCTAssertEqual(combined.count, 1)
        XCTAssertEqual(combined[0].valueGBP, 60)
    }

    /// Characterisation test: the day a new portfolio records its opening
    /// valuation is dropped, because that portfolio is not yet "established"
    /// (its inception day is not strictly before the day) but it already has a
    /// value. This documents current behaviour rather than endorsing it.
    func testCombinedValuationsDropInceptionDayWhenNewPortfolioAlreadyHasAValue() {
        let aggregator = PortfolioRiskSeriesAggregator(
            inceptionDays: [day(0), day(2)]
        )

        let combined = aggregator.combinedValuations(from: [
            [
                valuePoint(day: 1, value: 100),
                valuePoint(day: 2, value: 100),
                valuePoint(day: 3, value: 100)
            ],
            [
                valuePoint(day: 2, value: 50),
                valuePoint(day: 3, value: 50)
            ]
        ])

        XCTAssertEqual(combined.map(\.date), [day(1), day(2), day(3)])
        XCTAssertEqual(combined.map(\.valueGBP), [100, 150, 150])
    }

    func testCombinedValuationsFromNoPortfoliosIsEmpty() {
        let aggregator = PortfolioRiskSeriesAggregator(inceptionDays: [])

        XCTAssertTrue(aggregator.combinedValuations(from: []).isEmpty)
    }

    // MARK: - Helpers

    private func day(_ offset: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let base = calendar.date(
            from: DateComponents(year: 2026, month: 12, day: 1)
        )!
        return calendar.date(byAdding: .day, value: offset, to: base)!
    }

    private func returnObservation(
        day offset: Int,
        dailyReturn: Double,
        startingValue: Double
    ) -> PortfolioRiskReturnObservation {
        PortfolioRiskReturnObservation(
            date: day(offset),
            dailyReturn: dailyReturn,
            startingValueGBP: startingValue
        )
    }

    private func valuePoint(day offset: Int, value: Decimal) -> PortfolioRiskValuePoint {
        PortfolioRiskValuePoint(date: day(offset), valueGBP: value)
    }
}

