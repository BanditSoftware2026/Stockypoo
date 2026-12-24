import Foundation

/// Sterling chart-axis labels in £, £k, £m or £bn.
enum CompactCurrencyAxisFormatter {

    static func string(from value: Double) -> String {
        let magnitude = abs(value)
        let divisor: Double
        let suffix: String

        switch magnitude {
        case 1_000_000_000...:
            (divisor, suffix) = (1_000_000_000, "bn")
        case 1_000_000...:
            (divisor, suffix) = (1_000_000, "m")
        case 1_000...:
            (divisor, suffix) = (1_000, "k")
        default:
            (divisor, suffix) = (1, "")
        }

        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.numberStyle = .decimal
        // Two places keep neighbouring ticks such as £12.5m and £13m distinct.
        formatter.maximumFractionDigits = suffix.isEmpty ? 0 : 2

        let amount = formatter.string(from: NSNumber(value: magnitude / divisor))
            ?? "\(magnitude / divisor)"
        return "\(value < 0 ? "-" : "")£\(amount)\(suffix)"
    }
}
