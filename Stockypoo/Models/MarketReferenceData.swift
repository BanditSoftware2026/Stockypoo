import Foundation

/// ISO 3166-1 alpha-2 country codes currently supported for investment trading.
enum CountryCode: String, CaseIterable, Identifiable {
    case unitedKingdom = "GB"
    case unitedStates = "US"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .unitedKingdom: return "United Kingdom"
        case .unitedStates: return "United States"
        }
    }

    init?(providerCountry: String) {
        switch providerCountry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "united kingdom", "uk", "great britain":
            self = .unitedKingdom
        case "united states", "united states of america", "usa", "us":
            self = .unitedStates
        default:
            return nil
        }
    }
}

/// Stockypoo's canonical exchange identifiers.
///
/// Provider-specific MIC codes are deliberately kept separate so that
/// changing market-data providers does not change Stockypoo's stored data.
enum StockExchange: String, CaseIterable, Identifiable {
    case londonStockExchange = "LSE"
    case alternativeInvestmentMarket = "AIM"
    case newYorkStockExchange = "NYSE"
    case nasdaq = "NASDAQ"
    case nyseAmerican = "NYSE American"

    var id: String { rawValue }

    var displayName: String { rawValue }


    var countryCode: CountryCode {
        switch self {
        case .londonStockExchange, .alternativeInvestmentMarket:
            return .unitedKingdom
        case .newYorkStockExchange, .nasdaq, .nyseAmerican:
            return .unitedStates
        }
    }

}

extension Stock {

    var country: CountryCode? {
        get { countryCode.flatMap { CountryCode(rawValue: $0) } }
        set { countryCode = newValue?.rawValue }
    }

    var stockExchange: StockExchange? {
        get { exchangeCode.flatMap { StockExchange(rawValue: $0) } }
        set { exchangeCode = newValue?.rawValue }
    }

}
