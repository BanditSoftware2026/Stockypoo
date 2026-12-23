import Foundation

/// Facts about one dividend, in its original currency.
struct DividendWithholdingInput {
    /// Listing country, used as a simplified proxy for the source country.
    let countryCode: String?
    /// Gross dividend before any deduction, in the original currency.
    let grossAmount: Decimal
    /// Broker-reported deduction in the same currency. Zero is a real value; nil means unknown.
    let actualWithholding: Decimal?
    /// Franked share of an Australian dividend, from zero to one. Nil means unknown.
    let frankedFraction: Decimal?
    let isSpecialDistribution: Bool
    let isKnownADR: Bool
    var paymentDate: Date? = nil
}

enum DividendWithholdingUnavailableReason: Equatable {
    case invalidAmount
    case missingCountry
    case ukStock
    case americanDepositaryReceipt
    case specialDistribution
    case datasetUnavailable
    case noRate
    case unverifiedRate
    case rateNotYetEffective
    case frankingUnknown
}

/// A treaty-rate estimate together with the values needed to snapshot it.
struct DividendWithholdingEstimate: Equatable {
    let rate: Decimal
    let amount: Decimal
    let countryCode: String
    let datasetVersion: String
}

enum DividendWithholdingResult: Equatable {
    case actual(amount: Decimal)
    case estimate(DividendWithholdingEstimate)
    case unavailable(DividendWithholdingUnavailableReason)
}
