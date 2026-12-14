import Foundation
import CryptoKit

enum AlphaVantageError: LocalizedError {
    case invalidAPIKey
    case rateLimitExceeded(message: String)
    case dailyRequestLimitReached
    case provider(message: String)
    case invalidResponse
    case invalidResponseDetails(String)
    case unsupportedOperation(String)

    var errorDescription: String? {
        switch self {
        case .invalidAPIKey:
            return "Alpha Vantage rejected the API key. Check the key and try again."
        case .rateLimitExceeded(let message):
            return message
        case .dailyRequestLimitReached:
            return "Stockypoo has used the 25 Alpha Vantage requests available for this API key today. Remaining corporate actions will resume after the daily allowance resets."
        case .provider(let message):
            return message
        case .invalidResponse:
            return "Alpha Vantage returned a response Stockypoo could not understand."
        case .invalidResponseDetails(let details):
            return "Alpha Vantage response could not be read: \(details)"
        case .unsupportedOperation(let operation):
            return "Alpha Vantage does not provide \(operation) through this adapter."
        }
    }
}

/// Alpha Vantage supplies corporate-action data. Twelve Data remains the
/// primary provider for daily prices and foreign-exchange rates.
struct AlphaVantageProvider: MarketDataProvider, MarketDataStockSplitProvider, MarketDataFullHistoryCorporateActionsProvider {
    let identifier = "alpha-vantage"

    private let apiKey: String
    private let session: URLSession

    private static let rateLimiter = AlphaVantageRequestRateLimiter()

    init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    func testConnection() async throws -> String {
        let _: SymbolSearchResponse = try await request(
            function: "SYMBOL_SEARCH",
            parameters: [URLQueryItem(name: "keywords", value: "IBM")]
        )
        return "Connected to Alpha Vantage."
    }

    func fetchDailyPrices(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataPricePoint] {
        throw AlphaVantageError.unsupportedOperation("daily price history")
    }

    func fetchDividendEvents(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataDividendEvent] {
        let response: DividendResponse = try await requestCorporateAction(
            function: "DIVIDENDS",
            parameters: [URLQueryItem(name: "symbol", value: Self.alphaVantageSymbol(for: instrument))]
        )

        let formatter = Self.dateFormatter
        return try response.data.compactMap { item in
            guard let exDate = formatter.date(from: item.exDividendDate) else {
                throw AlphaVantageError.invalidResponseDetails(
                    "Invalid dividend ex-dividend date '\(item.exDividendDate)' for \(instrument.symbol)."
                )
            }
            guard exDate >= startDate && exDate <= endDate else {
                return nil
            }
            guard let amount = Self.decimal(item.amount) else {
                throw AlphaVantageError.invalidResponseDetails(
                    "Invalid dividend amount '\(item.amount)' for \(instrument.symbol) on \(item.exDividendDate)."
                )
            }
            guard amount >= .zero else {
                throw AlphaVantageError.invalidResponseDetails(
                    "Negative dividend amount '\(item.amount)' for \(instrument.symbol) on \(item.exDividendDate)."
                )
            }
            // Alpha Vantage can include zero-value placeholder records.
            // They are not payable dividends and should not fail the full sync.
            guard amount > .zero else {
                return nil
            }

            return MarketDataDividendEvent(
                exDate: exDate,
                amountPerShare: amount,
                currencyCode: instrument.currencyCode.uppercased(),
                paymentDate: Self.optionalDate(item.paymentDate),
                recordDate: Self.optionalDate(item.recordDate),
                eventTypeRawValue: "cash"
            )
        }
    }

    func fetchStockSplits(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataStockSplitEvent] {
        let response: SplitResponse = try await requestCorporateAction(
            function: "SPLITS",
            parameters: [URLQueryItem(name: "symbol", value: Self.alphaVantageSymbol(for: instrument))]
        )

        let formatter = Self.dateFormatter
        return try response.data.compactMap { item in
            guard let effectiveDate = formatter.date(from: item.effectiveDate) else {
                throw AlphaVantageError.invalidResponseDetails(
                    "Invalid split effective date '\(item.effectiveDate)' for \(instrument.symbol)."
                )
            }
            guard effectiveDate >= startDate && effectiveDate <= endDate else {
                return nil
            }

            guard let (numerator, denominator) = Self.splitRatio(from: item.splitFactor) else {
                throw AlphaVantageError.invalidResponseDetails(
                    "Invalid split factor '\(item.splitFactor)' for \(instrument.symbol) on \(item.effectiveDate)."
                )
            }

            return MarketDataStockSplitEvent(
                effectiveDate: effectiveDate,
                numerator: numerator,
                denominator: denominator
            )
        }
    }

    private func requestCorporateAction<Response: Decodable>(
        function: String,
        parameters: [URLQueryItem]
    ) async throws -> Response {
        do {
            return try await request(function: function, parameters: parameters)
        } catch let error as AlphaVantageError {
            switch error {
            case .rateLimitExceeded:
                let providerError = MarketDataProviderError.rateLimited(
                    message: error.localizedDescription
                )
                await ProviderRequestGate.shared.record(providerError, for: requestQuotaIdentifier)
                throw providerError
            case .dailyRequestLimitReached:
                let providerError = MarketDataProviderError.dailyRequestLimitReached(
                    message: error.localizedDescription
                )
                await ProviderRequestGate.shared.record(
                    providerError,
                    for: requestQuotaIdentifier,
                    dailyQuotaResetDate: dailyQuotaResetDate(after: Date())
                )
                throw providerError
            default:
                throw error
            }
        }
    }

    private func request<Response: Decodable>(
        function: String,
        parameters: [URLQueryItem]
    ) async throws -> Response {
        guard !apiKey.isEmpty else {
            throw AlphaVantageError.invalidAPIKey
        }

        var components = URLComponents(string: "https://www.alphavantage.co/query")
        components?.queryItems = [
            URLQueryItem(name: "function", value: function)
        ] + parameters + [
            URLQueryItem(name: "apikey", value: apiKey)
        ]

        guard let url = components?.url else {
            throw AlphaVantageError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        // Leave a safety margin beyond Alpha Vantage's one-request-per-second
        // guidance. The shared actor also protects against overlapping calls
        // from separate provider instances using the same API key.
        try await ProviderRequestGate.shared.waitTurn(for: requestQuotaIdentifier)
        do {
            try await Self.rateLimiter.reserveRequest(apiKey: apiKey)
        } catch AlphaVantageError.dailyRequestLimitReached {
            let providerError = MarketDataProviderError.dailyRequestLimitReached(
                message: AlphaVantageError.dailyRequestLimitReached.localizedDescription
            )
            await ProviderRequestGate.shared.record(
                providerError,
                for: requestQuotaIdentifier,
                dailyQuotaResetDate: dailyQuotaResetDate(after: Date())
            )
            throw providerError
        }

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AlphaVantageError.invalidResponseDetails("The server response was not an HTTP response.")
        }
        if httpResponse.statusCode == 429 {
            let providerError = MarketDataProviderError.rateLimited(
                message: "Alpha Vantage has temporarily rate limited requests.",
                retryAfter: MarketDataProviderError.retryDate(from: httpResponse)
            )
            await ProviderRequestGate.shared.record(providerError, for: requestQuotaIdentifier)
            throw providerError
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let body = Self.responsePreview(data)
            throw AlphaVantageError.invalidResponseDetails(
                "HTTP \(httpResponse.statusCode). \(body)"
            )
        }

        let decoder = JSONDecoder()
        if let apiError = try? decoder.decode(APIErrorResponse.self, from: data) {
            if let message = apiError.errorMessage, !message.isEmpty {
                throw AlphaVantageError.provider(message: message)
            }
            if let message = apiError.information, !message.isEmpty {
                if Self.isRateLimitMessage(message) {
                    let providerError = MarketDataProviderError.rateLimited(message: message)
                    await ProviderRequestGate.shared.record(providerError, for: requestQuotaIdentifier)
                    throw AlphaVantageError.rateLimitExceeded(message: message)
                }
                throw AlphaVantageError.provider(message: message)
            }
            if let message = apiError.note, !message.isEmpty {
                if Self.isRateLimitMessage(message) {
                    let providerError = MarketDataProviderError.rateLimited(message: message)
                    await ProviderRequestGate.shared.record(providerError, for: requestQuotaIdentifier)
                    throw AlphaVantageError.rateLimitExceeded(message: message)
                }
                // A Note is not automatically a rate-limit response. Preserve
                // the provider's actual explanation for diagnostics.
                throw AlphaVantageError.provider(message: message)
            }
        }

        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            let preview = Self.responsePreview(data)
            throw AlphaVantageError.invalidResponseDetails(
                "JSON decoding failed: \(error.localizedDescription). Response: \(preview)"
            )
        }
    }

    private static func alphaVantageSymbol(for instrument: MarketDataInstrument) -> String {
        let storedParts = instrument.providerInstrumentID.split(separator: ":", maxSplits: 1)
        let baseSymbol = storedParts.count == 2
            ? String(storedParts[1])
            : instrument.symbol

        switch instrument.exchangeCode.uppercased() {
        case "LSE", "AIM":
            return baseSymbol.hasSuffix(".LON") ? baseSymbol : baseSymbol + ".LON"
        default:
            return baseSymbol
        }
    }

    private static func isRateLimitMessage(_ message: String) -> Bool {
        let lowercased = message.lowercased()
        return lowercased.contains("call frequency") ||
            lowercased.contains("rate limit") ||
            lowercased.contains("requests per minute") ||
            lowercased.contains("request per second") ||
            lowercased.contains("requests per second") ||
            lowercased.contains("requests per day") ||
            lowercased.contains("standard api call frequency")
    }

    private static func responsePreview(_ data: Data) -> String {
        let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "<non-text response>"
        return String(text.prefix(600))
    }

    private static func decimal(_ value: String) -> Decimal? {
        Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Alpha Vantage commonly returns split_factor as a decimal multiplier
    /// (for example, "4.0000"). Also accepts a ratio string such as "4/1".
    private static func splitRatio(from value: String) -> (Decimal, Decimal)? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
            .count == 2
            ? value.split(separator: ":", omittingEmptySubsequences: false)
            : value.split(separator: "/", omittingEmptySubsequences: false)

        if parts.count == 2,
           let numerator = decimal(String(parts[0])),
           let denominator = decimal(String(parts[1])),
           numerator > .zero,
           denominator > .zero {
            return (numerator, denominator)
        }

        guard let factor = decimal(value), factor > .zero else {
            return nil
        }
        return (factor, 1)
    }

    private static func optionalDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        return dateFormatter.date(from: value)
    }

    private static var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private struct DividendResponse: Decodable {
        let data: [DividendItem]
    }

    private struct DividendItem: Decodable {
        let exDividendDate: String
        let paymentDate: String?
        let recordDate: String?
        let amount: String

        enum CodingKeys: String, CodingKey {
            case exDividendDate = "ex_dividend_date"
            case paymentDate = "payment_date"
            case recordDate = "record_date"
            case amount
        }
    }

    private struct SplitResponse: Decodable {
        let data: [SplitItem]
    }

    private struct SplitItem: Decodable {
        let effectiveDate: String
        let splitFactor: String

        enum CodingKeys: String, CodingKey {
            case effectiveDate = "effective_date"
            case splitFactor = "split_factor"
        }
    }

    private struct SymbolSearchResponse: Decodable {
        let bestMatches: [[String: String]]?

        enum CodingKeys: String, CodingKey {
            case bestMatches = "bestMatches"
        }
    }

    private struct APIErrorResponse: Decodable {
        let errorMessage: String?
        let information: String?
        let note: String?

        enum CodingKeys: String, CodingKey {
            case errorMessage = "Error Message"
            case information = "Information"
            case note = "Note"
        }
    }
}


/// Serialises Alpha Vantage requests and enforces a minimum two-second
/// interval between request start times to stay clear of the free-tier
/// per-second burst limit.
private actor AlphaVantageRequestRateLimiter {
    private let minimumInterval: TimeInterval = 2
    private let dailyRequestLimit = 25
    private var nextRequestDate = Date.distantPast
    private let defaults = UserDefaults.standard

    func reserveRequest(apiKey: String) async throws {
        let now = Date()
        let keyDigest = SHA256.hash(data: Data(apiKey.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let prefix = "Stockypoo.AlphaVantage.dailyBudget.\(keyDigest)"
        let dayKey = prefix + ".day"
        let countKey = prefix + ".count"

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = calendar.startOfDay(for: now)
        let storedDay = Date(timeIntervalSince1970: defaults.double(forKey: dayKey))
        var requestCount = calendar.isDate(storedDay, inSameDayAs: today)
            ? defaults.integer(forKey: countKey)
            : 0

        guard requestCount < dailyRequestLimit else {
            throw AlphaVantageError.dailyRequestLimitReached
        }

        requestCount += 1
        defaults.set(today.timeIntervalSince1970, forKey: dayKey)
        defaults.set(requestCount, forKey: countKey)

        // Reserve the daily allowance before waiting so concurrent requests
        // cannot exceed the provider's quota.
        let scheduledDate = max(now, nextRequestDate)
        nextRequestDate = scheduledDate.addingTimeInterval(minimumInterval)

        let delay = scheduledDate.timeIntervalSince(now)
        guard delay > 0 else { return }

        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }
}
