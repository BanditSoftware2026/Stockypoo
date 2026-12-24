import Foundation

/// Works out dividend withholding without touching Core Data or the network.
///
/// Amounts are not rounded and stay in the dividend's original currency.
struct DividendWithholdingCalculator {

    /// A broker figure always wins. Otherwise returns a treaty-rate estimate,
    /// or the reason one cannot be made. A missing estimate is never zero.
    func calculate(
        _ input: DividendWithholdingInput,
        using dataset: DividendWithholdingRateDataset?
    ) -> DividendWithholdingResult {
        guard input.grossAmount >= .zero else {
            return .unavailable(.invalidAmount)
        }

        if let actual = input.actualWithholding {
            guard actual >= .zero, actual <= input.grossAmount else {
                return .unavailable(.invalidAmount)
            }
            return .actual(amount: actual)
        }

        let country = (input.countryCode ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        guard !country.isEmpty else { return .unavailable(.missingCountry) }
        guard country != "GB" else { return .unavailable(.ukStock) }
        guard !input.isKnownADR else { return .unavailable(.americanDepositaryReceipt) }
        guard !input.isSpecialDistribution else { return .unavailable(.specialDistribution) }
        guard let dataset else { return .unavailable(.datasetUnavailable) }

        guard let rate = dataset.verifiedTreatyRate(for: country) else {
            let hasRecord = dataset.records.contains {
                $0.sourceCountry.uppercased() == country
            }
            return .unavailable(hasRecord ? .unverifiedRate : .noRate)
        }

        let effectiveDate = dataset.records.first {
            $0.sourceCountry.uppercased() == country
        }?.effectiveDate
        if let paid = input.paymentDate, let effectiveDate, paid < effectiveDate {
            return .unavailable(.rateNotYetEffective)
        }

        var eligibleAmount = input.grossAmount

        if country == "AU" {
            guard let franked = input.frankedFraction else {
                return .unavailable(.frankingUnknown)
            }
            guard (Decimal.zero...Decimal(1)).contains(franked) else {
                return .unavailable(.invalidAmount)
            }
            eligibleAmount *= Decimal(1) - franked
        }

        return .estimate(
            DividendWithholdingEstimate(
                rate: rate,
                amount: eligibleAmount * rate,
                countryCode: country,
                datasetVersion: dataset.generatedAt
            )
        )
    }
}
