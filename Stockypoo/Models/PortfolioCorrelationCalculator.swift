import Foundation

enum PortfolioCorrelationCalculator {
    static let minimumObservations = 20

    static func returns(from prices: [Date: Decimal]) -> [Date: Double] {
        let ordered = prices
            .filter { $0.value > .zero }
            .sorted { $0.key < $1.key }

        guard ordered.count > 1 else { return [:] }

        var result: [Date: Double] = [:]
        for index in 1..<ordered.count {
            let previous = NSDecimalNumber(decimal: ordered[index - 1].value).doubleValue
            let current = NSDecimalNumber(decimal: ordered[index].value).doubleValue
            guard previous.isFinite, current.isFinite, previous > 0 else { continue }
            let change = current / previous - 1
            guard change.isFinite else { continue }
            result[ordered[index].key] = change
        }
        return result
    }

    static func coefficient(
        first: [Date: Double],
        second: [Date: Double],
        minimumObservations: Int = minimumObservations
    ) -> (value: Double?, count: Int) {
        let commonDates = Set(first.keys).intersection(second.keys).sorted()
        let pairs = commonDates.compactMap { date -> (Double, Double)? in
            guard let x = first[date], let y = second[date],
                  x.isFinite, y.isFinite else { return nil }
            return (x, y)
        }

        guard pairs.count >= minimumObservations else {
            return (nil, pairs.count)
        }

        let count = Double(pairs.count)
        let meanX = pairs.reduce(0) { $0 + $1.0 } / count
        let meanY = pairs.reduce(0) { $0 + $1.1 } / count

        // Floating-point averaging can leave tiny residual variance for a
        // mathematically constant series. Treat variation below this relative
        // precision threshold as zero rather than reporting a spurious value.
        let rangeX = (pairs.map(\.0).max() ?? meanX) - (pairs.map(\.0).min() ?? meanX)
        let rangeY = (pairs.map(\.1).max() ?? meanY) - (pairs.map(\.1).min() ?? meanY)
        let toleranceX = max(1, abs(meanX)) * 1e-12
        let toleranceY = max(1, abs(meanY)) * 1e-12
        guard rangeX > toleranceX, rangeY > toleranceY else {
            return (nil, pairs.count)
        }

        var covariance = 0.0
        var varianceX = 0.0
        var varianceY = 0.0

        for (x, y) in pairs {
            let dx = x - meanX
            let dy = y - meanY
            covariance += dx * dy
            varianceX += dx * dx
            varianceY += dy * dy
        }

        guard varianceX > 0, varianceY > 0 else {
            return (nil, pairs.count)
        }

        let value = covariance / sqrt(varianceX * varianceY)
        guard value.isFinite else { return (nil, pairs.count) }
        return (min(1, max(-1, value)), pairs.count)
    }

    static func coefficientFromPrices(
        first: [Date: Decimal],
        second: [Date: Decimal],
        minimumObservations: Int = minimumObservations
    ) -> (value: Double?, count: Int) {
        let commonDates = Set(first.keys).intersection(second.keys).sorted()
        guard commonDates.count > 1 else { return (nil, 0) }
        var firstReturns: [Date: Double] = [:]
        var secondReturns: [Date: Double] = [:]
        for index in 1..<commonDates.count {
            let previousDate = commonDates[index - 1]
            let currentDate = commonDates[index]
            guard let firstPrevious = first[previousDate],
                  let firstCurrent = first[currentDate],
                  let secondPrevious = second[previousDate],
                  let secondCurrent = second[currentDate] else { continue }
            let firstBase = NSDecimalNumber(decimal: firstPrevious).doubleValue
            let firstValue = NSDecimalNumber(decimal: firstCurrent).doubleValue
            let secondBase = NSDecimalNumber(decimal: secondPrevious).doubleValue
            let secondValue = NSDecimalNumber(decimal: secondCurrent).doubleValue
            guard firstBase.isFinite, firstValue.isFinite,
                  secondBase.isFinite, secondValue.isFinite,
                  firstBase > 0, firstValue > 0,
                  secondBase > 0, secondValue > 0 else { continue }
            firstReturns[currentDate] = firstValue / firstBase - 1
            secondReturns[currentDate] = secondValue / secondBase - 1
        }
        return coefficient(
            first: firstReturns,
            second: secondReturns,
            minimumObservations: minimumObservations
        )
    }

    static func matrix(
        holdings: [PortfolioCorrelationHolding],
        minimumObservations: Int = minimumObservations
    ) -> [PortfolioCorrelationCell] {
        var cells: [PortfolioCorrelationCell] = []

        for firstIndex in holdings.indices {
            for secondIndex in firstIndex..<holdings.count {
                let first = holdings[firstIndex]
                let second = holdings[secondIndex]
                let result: (value: Double?, count: Int)
                if firstIndex == secondIndex {
                    let count = returns(from: first.prices).count
                    result = (count >= minimumObservations ? 1.0 : nil, count)
                } else {
                    let result = coefficientFromPrices(
                        first: first.prices,
                        second: second.prices,
                        minimumObservations: minimumObservations
                    )
                    cells.append(PortfolioCorrelationCell(
                        firstStockID: first.stockID, secondStockID: second.stockID,
                        firstSymbol: first.symbol, secondSymbol: second.symbol,
                        coefficient: result.value, observationCount: result.count
                    ))
                    continue
                }
                cells.append(
                    PortfolioCorrelationCell(
                        firstStockID: first.stockID,
                        secondStockID: second.stockID,
                        firstSymbol: first.symbol,
                        secondSymbol: second.symbol,
                        coefficient: result.value,
                        observationCount: result.count
                    )
                )
            }
        }
        return cells
    }
}
