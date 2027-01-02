import Foundation

/// Value-weighted beta of a set of holdings and cash, using provider betas.
struct PortfolioBetaCalculator {

    /// Cash has a beta of zero. Holdings without a beta are left out of both
    /// sides of the weighting, so they are never treated as zero. Cash with no
    /// holdings has a beta of zero. The result is nil when there is neither, or
    /// when there are holdings but none has both a valuation and a beta.
    func calculate(
        holdings: [PortfolioRiskHoldingExposure],
        cashGBP: Decimal,
        unpricedHoldingCount: Int
    ) -> PortfolioBeta {
        var investedGBP = Decimal.zero
        var coveredGBP = Decimal.zero
        var weightedBetaGBP = 0.0

        for holding in holdings where holding.valueGBP > .zero {
            investedGBP += holding.valueGBP
            guard let beta = holding.beta, beta.isFinite else { continue }
            coveredGBP += holding.valueGBP
            weightedBetaGBP += double(holding.valueGBP) * beta
        }

        let cash = max(Decimal.zero, cashGBP)
        let denominator = coveredGBP + cash
        // An unpriced holding is still a holding, so its portfolio is not cash-only.
        let isCashOnly = cash > .zero
            && investedGBP == .zero
            && unpricedHoldingCount <= 0

        return PortfolioBeta(
            beta: coveredGBP > .zero || isCashOnly
                ? weightedBetaGBP / double(denominator)
                : nil,
            coveragePercent: investedGBP > .zero
                ? double(coveredGBP / investedGBP * 100)
                : 0,
            hasPricedHoldings: investedGBP > .zero,
            unpricedHoldingCount: max(0, unpricedHoldingCount)
        )
    }

    private func double(_ value: Decimal) -> Double {
        NSDecimalNumber(decimal: value).doubleValue
    }
}
