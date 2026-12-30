import Foundation

/// The London Strategic Edge market that serves a benchmark's daily candles.
enum MarketIndexProviderMarket: String {
    case indices
    case commodities
}

/// Catalogue categories. The raw value is what `MarketIndex.market` stores.
enum MarketIndexCategory: String {
    case london = "London"
    case unitedStates = "United States"
    case europe = "Europe"
    case global = "Global"
    case emergingMarkets = "Emerging Markets"
    case broadCommodities = "Commodities · Broad"
    case metals = "Commodities · Metals"
    case energy = "Commodities · Energy"
    case agriculture = "Commodities · Agriculture"

    /// Also reads the headings stored by earlier versions of the catalogue.
    init?(storedMarket: String) {
        switch storedMarket {
        case "Germany", "Eurozone":
            self = .europe
        case "Commodities · Precious Metals", "Commodities · Industrial Metals":
            self = .metals
        default:
            self.init(rawValue: storedMarket)
        }
    }

    var isCommodity: Bool {
        switch self {
        case .broadCommodities, .metals, .energy, .agriculture:
            return true
        case .london, .unitedStates, .europe, .global, .emergingMarkets:
            return false
        }
    }

    /// Routes broad commodity benchmarks (such as DJCI) through the
    /// indices endpoint. Only individual commodity price series use
    /// the commodities endpoint.
    var providerMarket: MarketIndexProviderMarket {
        switch self {
        case .metals, .energy, .agriculture:
            return .commodities
        case .london, .unitedStates, .europe, .global, .emergingMarkets, .broadCommodities:
            return .indices
        }
    }

    var sectionTitle: String {
        isCommodity
            ? rawValue.replacingOccurrences(of: " · ", with: " — ")
            : "\(rawValue) Indices"
    }
}

/// One headed group in the benchmark catalogue.
struct MarketIndexSection<Item>: Identifiable {
    let title: String
    let isCommodity: Bool
    let items: [Item]

    var id: String { title }
}
