import Foundation

/// ISO 3166-1 alpha-2 country codes currently supported for investment trading.
enum CountryCode: String, CaseIterable, Identifiable {
    case unitedKingdom = "GB"
    case unitedStates = "US"
    case canada = "CA"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .unitedKingdom: return "United Kingdom"
        case .unitedStates: return "United States"
        case .canada: return "Canada"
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


    /// Commodities are not tied to a country.
    var countryCode: CountryCode? {
        switch self {
        case .londonStockExchange, .alternativeInvestmentMarket:
            return .unitedKingdom
        case .newYorkStockExchange, .nasdaq, .nyseAmerican:
            return .unitedStates
        }
    }

}

/// London Strategic Edge markets that Stockypoo can price and value in GBP.
enum LondonStrategicEdgeMarket: String, CaseIterable, Identifiable {
    case ukStocks = "uk_stocks"
    case usStocks = "us_stocks"
    case caStocks = "ca_stocks"
    case commodities = "commodities"
    case euStocks = "eu_stocks"
    case crypto = "crypto"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ukStocks: return "UK shares"
        case .usStocks: return "US shares"
        case .caStocks: return "Canada"
        case .commodities: return "Commodities"
        case .euStocks: return "European shares"
        case .crypto: return "Crypto"
        }
    }

    var currencyCode: String {
        switch self {
        case .ukStocks: return CurrencyCode.gbx
        case .usStocks: return CurrencyCode.usd
        case .caStocks: return "CAD"
        case .commodities: return CurrencyCode.usd
        case .crypto: return ""
        case .euStocks: return "EUR"
        }
    }

    /// Commodities, European shares and crypto are not tied to a listing country.
    var countryCode: CountryCode? {
        switch self {
        case .ukStocks: return .unitedKingdom
        case .usStocks: return .unitedStates
        case .caStocks: return .canada
        case .commodities, .euStocks, .crypto: return nil
        }
    }

    var exchangeCode: String {
        switch self {
        case .ukStocks: return StockExchange.londonStockExchange.rawValue
        case .usStocks: return "US"
        case .caStocks: return "CA"
        case .commodities: return "COMMODITY"
        case .euStocks: return "EU"
        case .crypto: return "CRYPTO"
        }
    }

    init?(exchangeCode: String) {
        switch exchangeCode.uppercased() {
        case "LSE", "AIM": self = .ukStocks
        case "US", "NYSE", "NASDAQ", "NYSE AMERICAN": self = .usStocks
        case "CA": self = .caStocks
        case "COMMODITY": self = .commodities
        case "EU": self = .euStocks
        case "CRYPTO": self = .crypto
        default: return nil
        }
    }
}


extension Stock {

    var londonStrategicEdgeMarket: LondonStrategicEdgeMarket? {
        marketCode.flatMap(LondonStrategicEdgeMarket.init(rawValue:))
            ?? LondonStrategicEdgeMarket(exchangeCode: exchangeCode ?? "")
    }

    var country: CountryCode? {
        get { countryCode.flatMap { CountryCode(rawValue: $0) } }
        set { countryCode = newValue?.rawValue }
    }

    var stockExchange: StockExchange? {
        get { exchangeCode.flatMap { StockExchange(rawValue: $0) } }
        set { exchangeCode = newValue?.rawValue }
    }

}
