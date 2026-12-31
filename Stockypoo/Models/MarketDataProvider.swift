import Foundation

enum MarketDataProviderError: LocalizedError {
    case rateLimited(message: String, retryAfter: Date? = nil)
    case dailyRequestLimitReached(message: String)

    var pausesCatalogueQueue: Bool {
        switch self {
        case .rateLimited, .dailyRequestLimitReached:
            return true
        }
    }

    var errorDescription: String? {
        switch self {
        case .rateLimited(let message, _), .dailyRequestLimitReached(let message):
            return message
        }
    }

    static func retryDate(from response: HTTPURLResponse, now: Date = Date()) -> Date? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }

        if let seconds = TimeInterval(value), seconds >= 0 {
            return now.addingTimeInterval(seconds)
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        return formatter.date(from: value)
    }
}

/// Coordinates request starts and provider-wide cooldowns across every
/// synchronisation service. Cooldowns survive app launches; short spacing
/// prevents bursts when separate stocks refresh at the same time.
actor ProviderRequestGate {
    static let shared = ProviderRequestGate()

    private enum CooldownReason: String {
        case rateLimited
        case dailyRequestLimitReached
    }

    private let minimumInterval: TimeInterval
    private let defaults: UserDefaults
    private var nextRequestDate: [String: Date] = [:]

    init(
        minimumInterval: TimeInterval = 0.5,
        defaults: UserDefaults = .standard
    ) {
        self.minimumInterval = max(0, minimumInterval)
        self.defaults = defaults
    }

    func waitTurn(for providerIdentifier: String) async throws {
        let key = cooldownKey(for: providerIdentifier)

        while true {
            try Task.checkCancellation()

            let now = Date()
            if let cooldown = defaults.object(forKey: key) as? Date,
               cooldown > now {
                let storedMessage = defaults.string(forKey: messageKey(for: providerIdentifier))
                    ?? "The \(providerIdentifier) data provider is temporarily unavailable."
                let message = "\(storedMessage) Try again after \(cooldown.formatted(date: .abbreviated, time: .shortened))."
                let retryError: MarketDataProviderError
                let reason = CooldownReason(
                    rawValue: defaults.string(forKey: reasonKey(for: providerIdentifier)) ?? ""
                )
                switch reason {
                case .some(.dailyRequestLimitReached):
                    retryError = .dailyRequestLimitReached(message: message)
                case .some(.rateLimited), .none:
                    retryError = .rateLimited(message: message, retryAfter: cooldown)
                }
                throw retryError
            }

            let scheduledDate = nextRequestDate[providerIdentifier] ?? now
            if scheduledDate <= now {
                // No suspension occurs between checking and reserving this slot.
                nextRequestDate[providerIdentifier] = now.addingTimeInterval(minimumInterval)
                return
            }

            let delay = scheduledDate.timeIntervalSince(now)
            try await Task.sleep(
                nanoseconds: UInt64(min(delay, 60) * 1_000_000_000)
            )
        }
    }

    func record(
        _ error: MarketDataProviderError,
        for providerIdentifier: String,
        dailyQuotaResetDate: Date? = nil
    ) {
        let now = Date()
        let requestedUntil: Date
        let reason: CooldownReason
        let message: String

        switch error {
        case .rateLimited(let errorMessage, let retryAfter):
            let proposed = retryAfter.flatMap { date in
                date.timeIntervalSince1970.isFinite ? date : nil
            } ?? now.addingTimeInterval(60)
            requestedUntil = min(
                max(proposed, now.addingTimeInterval(5)),
                now.addingTimeInterval(24 * 60 * 60)
            )
            reason = .rateLimited
            message = errorMessage

        case .dailyRequestLimitReached(let errorMessage):
            let proposedReset = dailyQuotaResetDate.flatMap { date in
                date.timeIntervalSince1970.isFinite && date > now ? date : nil
            }
            requestedUntil = proposedReset ?? Self.nextUTCMidnight(after: now)
            reason = .dailyRequestLimitReached
            message = errorMessage
        }

        let key = cooldownKey(for: providerIdentifier)
        let existing = defaults.object(forKey: key) as? Date ?? .distantPast
        guard requestedUntil > existing else { return }

        defaults.set(requestedUntil, forKey: key)
        defaults.set(reason.rawValue, forKey: reasonKey(for: providerIdentifier))
        defaults.set(message, forKey: messageKey(for: providerIdentifier))
    }

    func clearCooldown(for providerIdentifier: String) {
        nextRequestDate.removeValue(forKey: providerIdentifier)
        defaults.removeObject(forKey: cooldownKey(for: providerIdentifier))
        defaults.removeObject(forKey: reasonKey(for: providerIdentifier))
        defaults.removeObject(forKey: messageKey(for: providerIdentifier))
    }

    private static func nextUTCMidnight(after date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: date)!
        return calendar.startOfDay(for: tomorrow)
    }

    private func cooldownKey(for providerIdentifier: String) -> String {
        "providerRequestGate.cooldown.\(providerIdentifier)"
    }

    private func reasonKey(for providerIdentifier: String) -> String {
        "providerRequestGate.reason.\(providerIdentifier)"
    }

    private func messageKey(for providerIdentifier: String) -> String {
        "providerRequestGate.message.\(providerIdentifier)"
    }
}

/// Keeps quoted-currency units distinct. London prices may be quoted in pence
/// (GBp/GBX), which must not be treated as pounds (GBP).
enum MarketDataCurrencyCode {
    static func normalized(_ rawValue: String) -> String {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if value == CurrencyCode.gbPence || value.uppercased() == CurrencyCode.gbx {
            return CurrencyCode.gbx
        }
        return value.uppercased()
    }

    static func isPence(_ rawValue: String) -> Bool {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value == CurrencyCode.gbPence || value.uppercased() == CurrencyCode.gbx
    }
}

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
    var marketCode: String? = nil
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
    /// Fractional coin volume when the provider supplies quantity_units=coin.
    var volumeCoin: Decimal? = nil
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
    let dividendType: String?
    let frequency: Int?

    init(
        exDate: Date,
        amountPerShare: Decimal,
        currencyCode: String,
        paymentDate: Date? = nil,
        recordDate: Date? = nil,
        eventTypeRawValue: String = "cash",
        dividendType: String? = nil,
        frequency: Int? = nil
    ) {
        self.exDate = exDate
        self.amountPerShare = amountPerShare
        self.currencyCode = currencyCode
        self.paymentDate = paymentDate
        self.recordDate = recordDate
        self.eventTypeRawValue = eventTypeRawValue
        self.dividendType = dividendType
        self.frequency = frequency
    }
}

/// A normalized stock split. The ratio describes new shares received for
/// each old share: 4:1 is represented as numerator 4, denominator 1.
struct MarketDataStockSplitEvent {
    let effectiveDate: Date
    let numerator: Decimal
    let denominator: Decimal
    /// The provider's label, when it gives one.
    var actionTypeRawValue: String? = nil

    var ratio: Decimal {
        numerator / denominator
    }
}

/// How a change in share count is described. All types adjust quantities the
/// same way, using numerator / denominator.
enum StockSplitActionType: String {
    case split
    case consolidation
    case bonusIssue = "bonus_issue"

    /// Without a recognised label, a ratio below 1 is a consolidation. A bonus
    /// issue cannot be told apart from a split by its ratio.
    init(providerValue: String?, ratio: Decimal) {
        switch providerValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "bonus_issue", "bonus_shares", "bonus":
            self = .bonusIssue
        case "consolidation":
            self = .consolidation
        case "split":
            self = .split
        default:
            self = ratio < 1 ? .consolidation : .split
        }
    }

    var displayName: String {
        switch self {
        case .split: return "Split"
        case .consolidation: return "Consolidation"
        case .bonusIssue: return "Bonus issue"
        }
    }
}

/// The common interface implemented by each market-data supplier.
///
/// Implementations are responsible for translating the supplier's response
/// into Stockypoo's normalized types. All requested date ranges are inclusive.
protocol MarketDataRequestQuotaProvider {
    /// Stable identifier for the provider.
    var identifier: String { get }

    /// Providers sharing one API-key quota should return the same identifier.
    var requestQuotaIdentifier: String { get }

    /// The next reset instant for a daily quota. Providers may override this
    /// when their allowance resets at a time other than midnight UTC.
    func dailyQuotaResetDate(after date: Date) -> Date
}

protocol MarketDataProvider: MarketDataRequestQuotaProvider {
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

}

/// Supplies daily foreign-exchange rates using Stockypoo's base-to-quote convention.
protocol MarketDataExchangeRateProvider: MarketDataRequestQuotaProvider {
    func fetchDailyExchangeRates(
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataExchangeRatePoint]
}

/// A daily FX rate: one unit of base currency equals rate units of quote currency.
struct MarketDataExchangeRatePoint {
    let rateDate: Date
    let baseCurrencyCode: String
    let quoteCurrencyCode: String
    let rate: Decimal
}

protocol MarketDataStockSplitProvider: MarketDataRequestQuotaProvider {
    func fetchStockSplits(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataStockSplitEvent]
}

/// Marker for providers whose corporate-action endpoints return complete history
/// and whose adapters apply the requested date filter locally. Such providers
/// should be called once for a combined range, not once per uncovered segment.
protocol MarketDataFullHistoryCorporateActionsProvider { }

extension MarketDataRequestQuotaProvider {
    var requestQuotaIdentifier: String { identifier }

    func dailyQuotaResetDate(after date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: date)!
        return calendar.startOfDay(for: tomorrow)
    }
}

