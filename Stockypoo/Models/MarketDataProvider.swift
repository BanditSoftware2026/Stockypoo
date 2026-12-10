import Foundation

/// Identifies a Stockypoo investment to a market-data provider.
///
/// This value deliberately contains no Core Data objects. Provider adapters
/// can be implemented and tested independently of the app's persistence layer.
struct MarketDataInstrument {
    let stockID: UUID
    let symbol: String
    let exchangeCode: String
    let currencyCode: String
    let providerInstrumentID: String
}

/// A normalized daily price returned by any market-data provider.
///
/// `tradingDate` represents the exchange session date and must be normalized
/// to midnight UTC by the provider adapter. Prices remain in the instrument's
/// quoted currency; conversion to a portfolio's base currency happens later.
struct MarketDataPricePoint {
    let tradingDate: Date
    let openPrice: Decimal
    let highPrice: Decimal
    let lowPrice: Decimal
    let closePrice: Decimal
    let adjustedClosePrice: Decimal?
    let volume: Int64
    let currencyCode: String
}

/// The common interface implemented by each market-data supplier.
///
/// Implementations are responsible for translating the supplier's response
/// into Stockypoo's normalized types. The requested date range is inclusive.
protocol MarketDataProvider {
    /// Stable identifier for the provider, stored with imported market data.
    var identifier: String { get }

    /// Fetch daily prices for one instrument over an inclusive date range.
    func fetchDailyPrices(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataPricePoint]
}
