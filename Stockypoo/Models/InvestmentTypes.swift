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
}

enum TaxEventType: String, Codable, CaseIterable {
    case dividend
    case capitalGain
}

enum TransactionStatus: String, Codable, CaseIterable {
    case completed
    case cancelled
}