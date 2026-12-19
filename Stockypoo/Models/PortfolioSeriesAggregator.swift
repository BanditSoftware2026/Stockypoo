//
//  PortfolioSeriesAggregator.swift
//  Stockypoo
//
//  Created by graeme carmichael on 19/12/2026.
//

import Foundation

/// Combines per-portfolio return and valuation series into one "all portfolios"
/// series. Pure value logic with no Core Data dependency, so it can be unit
/// tested directly.
///
/// A day is published only when every portfolio that was already established
/// on that day has an observation for it. A portfolio is established on a day
/// when its inception day is strictly before that day.
struct PortfolioRiskSeriesAggregator {

    /// Inception day for each selected portfolio. The order must match the
    /// order of the per-portfolio series passed to the combine functions.
    let inceptionDays: [Date]

    /// Starting-value-weighted daily return across portfolios.
    func combinedReturns(
        from returnsByPortfolio: [[PortfolioRiskReturnObservation]]
    ) -> [PortfolioRiskReturnObservation] {
        struct DayTotals {
            var weightedReturn = 0.0
            var startingValue = 0.0
            var portfolioCount = 0
        }

        var totalsByDay: [Date: DayTotals] = [:]
        for portfolioReturns in returnsByPortfolio {
            for observation in portfolioReturns {
                let day = UTCDateBoundary.startOfDay(for: observation.date)
                var totals = totalsByDay[day] ?? DayTotals()
                totals.weightedReturn +=
                    observation.dailyReturn * observation.startingValueGBP
                totals.startingValue += observation.startingValueGBP
                totals.portfolioCount += 1
                totalsByDay[day] = totals
            }
        }

        return totalsByDay.compactMap { day, totals in
            // Do not publish a combined return for a day when an established
            // portfolio lacks a complete observation. Newly created portfolios
            // are excluded until their first baseline exists.
            guard totals.portfolioCount == establishedPortfolioCount(on: day),
                  totals.startingValue > 0 else {
                return nil
            }
            return PortfolioRiskReturnObservation(
                date: day,
                dailyReturn: totals.weightedReturn / totals.startingValue,
                startingValueGBP: totals.startingValue
            )
        }
        .sorted { $0.date < $1.date }
    }

    /// Total portfolio value per day, summed across portfolios.
    func combinedValuations(
        from pointsByPortfolio: [[PortfolioRiskValuePoint]]
    ) -> [PortfolioRiskValuePoint] {
        // Keyed by position rather than portfolio id so a portfolio is never
        // silently skipped while still being counted as expected.
        var valuesByDay: [Date: [Int: Decimal]] = [:]
        for (portfolioIndex, points) in pointsByPortfolio.enumerated() {
            for point in points {
                let day = UTCDateBoundary.startOfDay(for: point.date)
                valuesByDay[day, default: [:]][portfolioIndex] = point.valueGBP
            }
        }

        return valuesByDay.compactMap { day, values in
            // Include a portfolio's opening valuation on its inception day.
            guard values.count == valuationPortfolioCount(on: day) else {
                return nil
            }
            return PortfolioRiskValuePoint(
                date: day,
                valueGBP: values.values.reduce(Decimal.zero, +)
            )
        }
        .sorted { $0.date < $1.date }
    }

    private func establishedPortfolioCount(on day: Date) -> Int {
        inceptionDays.filter { $0 < day }.count
    }

    private func valuationPortfolioCount(on day: Date) -> Int {
        inceptionDays.filter { $0 <= day }.count
    }
}

