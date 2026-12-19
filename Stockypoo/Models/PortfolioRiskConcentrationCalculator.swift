import Foundation

struct PortfolioRiskConcentrationCalculator {

    func calculate(
        holdings: [PortfolioRiskHoldingExposure],
        cashGBP: Decimal,
        unpricedHoldingCount: Int,
        stalePriceCount: Int
    ) -> PortfolioRiskConcentration {
        let positiveHoldings = holdings.filter { $0.valueGBP > .zero }
        let totalInvested = positiveHoldings.reduce(Decimal.zero) {
            $0 + $1.valueGBP
        }
        let totalValue = totalInvested + max(Decimal.zero, cashGBP)

        let weightedHoldings = positiveHoldings
            .map { holding -> PortfolioRiskHoldingExposure in
                var result = holding
                result.weightPercent = totalValue > .zero
                    ? NSDecimalNumber(decimal: holding.valueGBP / totalValue * 100).doubleValue
                    : 0
                return result
            }
            .sorted { $0.valueGBP > $1.valueGBP }

        let countryGroups = Dictionary(grouping: positiveHoldings) {
            $0.countryCode.isEmpty ? "Unknown" : $0.countryCode.uppercased()
        }
        let countryAllocations = countryGroups.map { country, items in
            let value = items.reduce(Decimal.zero) { $0 + $1.valueGBP }
            return PortfolioRiskAllocation(
                label: country,
                valueGBP: value,
                weightPercent: totalValue > .zero
                    ? NSDecimalNumber(decimal: value / totalValue * 100).doubleValue
                    : 0
            )
        }
        .sorted { $0.valueGBP > $1.valueGBP }

        let topFiveValue = weightedHoldings.prefix(5).reduce(Decimal.zero) {
            $0 + $1.valueGBP
        }
        let largestValue = weightedHoldings.first?.valueGBP ?? .zero

        return PortfolioRiskConcentration(
            holdings: weightedHoldings,
            countryAllocations: countryAllocations,
            cashGBP: max(Decimal.zero, cashGBP),
            totalValueGBP: totalValue,
            largestHoldingPercent: totalValue > .zero
                ? NSDecimalNumber(decimal: largestValue / totalValue * 100).doubleValue
                : 0,
            topFiveHoldingsPercent: totalValue > .zero
                ? NSDecimalNumber(decimal: topFiveValue / totalValue * 100).doubleValue
                : 0,
            unpricedHoldingCount: max(0, unpricedHoldingCount),
            stalePriceCount: max(0, stalePriceCount)
        )
    }
}

