import Foundation

/// Currency codes the app compares against or stores. Codes are case-sensitive:
/// `gbPence` ("GBp") is pence, while `gbp` ("GBP") is pounds.
enum CurrencyCode {
    static let gbp = "GBP"
    static let gbx = "GBX"
    static let gbPence = "GBp"
    static let usd = "USD"
    static let usdt = "USDT"
}

extension Decimal {
    /// A price or cost per unit. Values under one keep the extra decimal places
    /// that low-priced coins need, instead of rounding to 0.00.
    func formattedPrice(currencyCode: String, locale: Locale = .current) -> String {
        let style = Decimal.FormatStyle.Currency(code: currencyCode, locale: locale)
        guard self != .zero, magnitude < 1 else { return formatted(style) }

        let hundredth = Decimal(1) / Decimal(100)
        let maximumPlaces = magnitude < hundredth ? 10 : 4
        return formatted(style.precision(.fractionLength(2...maximumPlaces)))
    }

    /// A held or traded quantity. Coins are divisible to eight decimal places.
    func formattedQuantity(locale: Locale = .current) -> String {
        formatted(Decimal.FormatStyle(locale: locale).precision(.fractionLength(0...8)))
    }
}
