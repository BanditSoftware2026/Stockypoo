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

/// A normalized dividend event returned by any market-data provider.
///
/// `exDate`, `paymentDate` and `recordDate`, when supplied, represent
/// calendar dates normalized to midnight UTC by the provider adapter.
/// `amountPerShare` is expressed in `currencyCode`, not a portfolio's
/// base currency. The event type remains provider-neutral raw text so that
/// different suppliers can be mapped without coupling the app to one API.
struct MarketDataDividendEvent {
    let exDate: Date
    let amountPerShare: Decimal
    let currencyCode: String
    let paymentDate: Date?
    let recordDate: Date?
    let eventTypeRawValue: String
}

/// A normalized stock split. The ratio describes new shares received for
/// each old share: 4:1 is represented as numerator 4, denominator 1.
struct MarketDataStockSplitEvent {
    let effectiveDate: Date
    let numerator: Decimal
    let denominator: Decimal

    var ratio: Decimal {
        numerator / denominator
    }
}

/// The common interface implemented by each market-data supplier.
///
/// Implementations are responsible for translating the supplier's response
/// into Stockypoo's normalized types. All requested date ranges are inclusive.
protocol MarketDataProvider {
    /// Stable identifier for the provider, stored with imported market data.
    var identifier: String { get }

    /// Fetch daily prices for one instrument over an inclusive date range.
    func fetchDailyPrices(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataPricePoint]

    /// Fetch dividend events for one instrument over an inclusive ex-date range.
    ///
    /// Providers should return each event once. Import code will validate and
    /// upsert events using the stock, ex-date and event identity available
    /// in the normalized data.
    func fetchDividendEvents(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataDividendEvent]

    /// Fetch stock splits for an inclusive effective-date range.
    func fetchStockSplits(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataStockSplitEvent]
}

extension MarketDataProvider {
    /// Existing price/dividend providers remain source-compatible when they
    /// do not supply corporate-action split data.
    func fetchStockSplits(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataStockSplitEvent] {
        []
    }
}
