import Foundation

struct PortfolioRiskCalculator {

    /// Uses only dates on which at least one held investment has a stored
    /// market-price bar. This avoids treating repeated weekend valuations as
    /// zero-return trading sessions and understating annualised volatility.
    /// A missing trading-day valuation is skipped rather than treated as a one-day return.
    func dailyReturns(
        from points: [PortfolioRiskValuePoint],
        tradingDates: Set<Date>
    ) -> [PortfolioRiskReturnObservation] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        // Normalise the trading calendar once. This avoids a linear scan and
        // calendar conversion for every snapshot.
        let tradingDays = Set(tradingDates.map { calendar.startOfDay(for: $0) })

        // Share duplicate-day selection with the service's valuation series.
        let ordered = PortfolioRiskValuePoint.latestPerUTCDay(from: points)
            .filter { tradingDays.contains(calendar.startOfDay(for: $0.date)) }
        guard ordered.count > 1 else { return [] }

        let tradingDayIndexes = tradingDays
            .sorted()
            .enumerated()
            .reduce(into: [Date: Int]()) { $0[$1.element] = $1.offset }

        var observations: [PortfolioRiskReturnObservation] = []
        var previous = ordered[0]

        for current in ordered.dropFirst() {
            let currentDay = calendar.startOfDay(for: current.date)
            let previousDay = calendar.startOfDay(for: previous.date)
            let isAdjacentTradingDay: Bool
            if let previousIndex = tradingDayIndexes[previousDay],
               let currentIndex = tradingDayIndexes[currentDay] {
                isAdjacentTradingDay = currentIndex == previousIndex + 1
            } else {
                isAdjacentTradingDay = false
            }

            guard isAdjacentTradingDay,
                  previous.valueGBP > .zero,
                  current.valueGBP >= .zero else {
                previous = current
                continue
            }

            let ratio = NSDecimalNumber(
                decimal: current.valueGBP / previous.valueGBP
            ).doubleValue
            let dailyReturn = ratio - 1
            if dailyReturn.isFinite && dailyReturn >= -1 {
                observations.append(
                    PortfolioRiskReturnObservation(
                        date: currentDay,
                        dailyReturn: dailyReturn,
                        startingValueGBP: NSDecimalNumber(
                            decimal: previous.valueGBP
                        ).doubleValue
                    )
                )
            }
            previous = current
        }
        return observations
    }

    func calculate(
        returns: [PortfolioRiskReturnObservation],
        valuationPoints: [PortfolioRiskValuePoint]? = nil,
        periodsPerYear: Double = 252
    ) -> PortfolioRiskMetrics? {
        let observations = returns.sorted { $0.date < $1.date }
            .filter { $0.dailyReturn.isFinite && $0.dailyReturn >= -1 }
        // A 20-session minimum avoids presenting a very noisy estimate as meaningful.
        guard observations.count >= 20 else { return nil }

        let drawdown: DrawdownSummary
        if let valuationPoints, !valuationPoints.isEmpty {
            drawdown = drawdownFromValuations(
                valuationPoints,
                defaultMaximumDate: observations[0].date
            )
        } else {
            drawdown = drawdownFromReturns(observations)
        }

        return PortfolioRiskMetrics(
            annualisedVolatilityPercent: annualisedVolatilityPercent(
                of: observations.map(\.dailyReturn),
                periodsPerYear: periodsPerYear
            ),
            maximumDrawdownPercent: drawdown.maximumPercent,
            currentDrawdownPercent: drawdown.currentPercent,
            maximumDrawdownDate: drawdown.maximumDate,
            observationCount: observations.count,
            drawdownSeries: drawdown.series
        )
    }

    // MARK: - Volatility

    /// Sample standard deviation of daily returns, annualised by the number
    /// of return periods in a year. Requires at least two returns.
    private func annualisedVolatilityPercent(
        of dailyReturns: [Double],
        periodsPerYear: Double
    ) -> Double {
        let mean = dailyReturns.reduce(0, +) / Double(dailyReturns.count)
        let squaredDeviationTotal = dailyReturns.reduce(0.0) {
            $0 + pow($1 - mean, 2)
        }
        let sampleVariance = squaredDeviationTotal / Double(dailyReturns.count - 1)
        return sqrt(sampleVariance) * sqrt(periodsPerYear) * 100
    }

    // MARK: - Drawdown

    /// Running drawdown state shared by both drawdown methods.
    private struct DrawdownSummary {
        var maximumPercent = 0.0
        var maximumDate: Date
        var currentPercent = 0.0
        var series: [PortfolioRiskDrawdownPoint] = []

        mutating func record(drawdown: Double, on date: Date) {
            currentPercent = drawdown
            if drawdown < maximumPercent {
                maximumPercent = drawdown
                maximumDate = date
            }
            series.append(PortfolioRiskDrawdownPoint(date: date, percentage: drawdown))
        }
    }

    /// Drawdown from successive actual valuations, not the filtered
    /// adjacent-day return series. A gap therefore cannot hide a loss.
    private func drawdownFromValuations(
        _ valuationPoints: [PortfolioRiskValuePoint],
        defaultMaximumDate: Date
    ) -> DrawdownSummary {
        var summary = DrawdownSummary(maximumDate: defaultMaximumDate)
        let orderedPoints = valuationPoints.sorted { $0.date < $1.date }
        var peakValue = orderedPoints[0].valueGBP
        summary.series.reserveCapacity(orderedPoints.count)
        for point in orderedPoints where point.valueGBP >= .zero {
            peakValue = max(peakValue, point.valueGBP)
            let drawdown = peakValue > .zero
                ? (NSDecimalNumber(decimal: point.valueGBP / peakValue).doubleValue - 1) * 100
                : 0
            summary.record(drawdown: drawdown, on: point.date)
        }
        return summary
    }

    /// Drawdown of an index compounded from daily returns, starting at 100.
    /// Used when no valuation series is supplied. Requires at least one return.
    private func drawdownFromReturns(
        _ observations: [PortfolioRiskReturnObservation]
    ) -> DrawdownSummary {
        var summary = DrawdownSummary(maximumDate: observations[0].date)
        var indexValue = 100.0
        var peakValue = 100.0
        summary.series.reserveCapacity(observations.count)
        for observation in observations {
            indexValue *= (1 + observation.dailyReturn)
            peakValue = max(peakValue, indexValue)
            summary.record(
                drawdown: (indexValue / peakValue - 1) * 100,
                on: observation.date
            )
        }
        return summary
    }
}

