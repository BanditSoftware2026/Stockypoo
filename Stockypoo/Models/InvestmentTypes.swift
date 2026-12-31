import Foundation

enum TradeType: String, Codable, CaseIterable {
    case buy
    case sell
}

enum AssetType: String, Codable, CaseIterable {
    case stock
    case etf
    case fund
    case commodity
    case crypto

    /// What one of this asset is called: a share, or otherwise a unit.
    var unitName: String {
        switch self {
        case .stock, .etf: return "share"
        case .fund, .commodity, .crypto: return "unit"
        }
    }

    var unitNamePlural: String { unitName + "s" }
}

enum TaxEventType: String, Codable, CaseIterable {
    case dividend
    case capitalGain
}

enum TransactionStatus: String, Codable, CaseIterable {
    case completed
    case cancelled
}