import Foundation

enum TwelveDataError: LocalizedError {
    case invalidURL
    case invalidAPIKey
    case rateLimitExceeded
    case provider(message: String, code: Int?)
    case invalidResponse
    case noPriceData
    case unusableSearchResults(Int)
    case unsupportedExchange(String)
    case unsupportedEndpoint(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "The Twelve Data request URL could not be created."
        case .invalidAPIKey:
            return "Twelve Data rejected the API key. Check the key and try again."
        case .rateLimitExceeded:
            return "The Twelve Data API limit has been reached. Please try again later."
        case .provider(let message, _):
            return message
        case .invalidResponse:
            return "Twelve Data returned a response Stockypoo could not understand."
        case .noPriceData:
            return "Twelve Data returned no daily prices for this instrument and date range."
        case .unusableSearchResults(let count):
            return "Twelve Data returned \(count) catalogue matches, but none contained the minimum instrument details Stockypoo needs."
        case .unsupportedExchange(let exchange):
            return "Stockypoo does not yet know the Twelve Data exchange code for \(exchange)."
        case .unsupportedEndpoint(let endpoint):
            return "The Twelve Data \(endpoint) endpoint has not yet been integrated."
        }
    }
}

/// A real instrument returned by Twelve Data's reference-data search.
struct TwelveDataInstrument: Identifiable, Equatable {
    let symbol: String
    let name: String
    let exchange: String
    let micCode: String
    let country: String
    let currencyCode: String
    let instrumentType: String
    let minimumPlan: String?

    var id: String { "\(micCode):\(symbol)" }

    var countryCode: CountryCode? {
        CountryCode(providerCountry: country)
    }

    var stockExchange: StockExchange? {
        TwelveDataProvider.stockExchange(forMIC: micCode)
    }

    var assetType: AssetType {
        let type = instrumentType.lowercased()
        if type.contains("etf") { return .etf }
        if type.contains("fund") { return .fund }
        return .stock
    }

    var providerInstrumentID: String { id }

    var isSupportedByStockypoo: Bool {
        countryCode != nil && stockExchange != nil
    }

}

/// First provider adapter. It translates Twelve Data responses into
/// Stockypoo's provider-neutral market-data models.
struct TwelveDataProvider: MarketDataProvider, MarketIndexDataProvider {

    let identifier = "twelve-data"

    private let apiKey: String
    private let session: URLSession

    init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    /// Checks the key against Twelve Data's one-credit API usage endpoint.
    func testConnection() async throws -> String {
        let response: APIUsageResponse = try await request(
            path: "api_usage",
            queryItems: []
        )

        guard let limit = response.planLimit else {
            return "Connected to Twelve Data. Your API plan details were not supplied."
        }

        return "Connected to Twelve Data. API allowance: \(limit) credits per minute."
    }

    /// Searches Twelve Data's reference catalogue by company name or ticker.
    /// Results include the exchange MIC and trading currency needed by Stockypoo.
    func searchInstruments(matching query: String) async throws -> [TwelveDataInstrument] {
        let cleanedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedQuery.isEmpty else {
            return []
        }

        let usage: APIUsageResponse = try await request(
            path: "api_usage",
            queryItems: []
        )
        let accountPlan = usage.planCategory ?? "basic"

        let response: SymbolSearchResponse = try await request(
            path: "symbol_search",
            queryItems: [
                URLQueryItem(name: "symbol", value: cleanedQuery),
                URLQueryItem(name: "outputsize", value: "120"),
                URLQueryItem(name: "show_plan", value: "true")
            ]
        )

        guard let results = response.data else {
            throw TwelveDataError.invalidResponse
        }

        // An empty catalogue result is a normal search outcome, not an API error.
        guard !results.isEmpty else { return [] }

        let instruments: [TwelveDataInstrument] = results.compactMap { item -> TwelveDataInstrument? in
            guard
                let symbol = item.symbol?.trimmingCharacters(in: .whitespacesAndNewlines),
                !symbol.isEmpty,
                let name = item.instrumentName?.trimmingCharacters(in: .whitespacesAndNewlines),
                !name.isEmpty,
                let exchange = item.exchange?.trimmingCharacters(in: .whitespacesAndNewlines),
                !exchange.isEmpty
            else {
                return nil
            }

            // Some catalogue responses omit secondary metadata. Recover the
            // well-known UK/US exchange details rather than silently dropping
            // an otherwise valid search result.
            let micCode = item.micCode?.isEmpty == false
                ? item.micCode!
                : Self.micCode(forExchangeName: exchange)

            guard let micCode else {
                return nil
            }

            let country = item.country?.isEmpty == false
                ? item.country!
                : Self.countryName(forMIC: micCode)

            guard let country else {
                return nil
            }

            let currency = item.currency?.isEmpty == false
                ? item.currency!
                : (country == "United Kingdom" ? "GBP" : "USD")

            return TwelveDataInstrument(
                symbol: symbol,
                name: name,
                exchange: exchange,
                micCode: micCode,
                country: country,
                currencyCode: MarketDataCurrencyCode.normalized(currency),
                instrumentType: item.instrumentType ?? "Common Stock",
                minimumPlan: item.access?.plan
            )
        }

        guard !instruments.isEmpty else {
            throw TwelveDataError.unusableSearchResults(results.count)
        }

        // Only show instruments supported by Stockypoo and accessible on
        // the connected account's subscription. Twelve Data's catalogue can
        // include symbols whose price data requires a higher plan.
        let availableInstruments = instruments.filter {
            $0.isSupportedByStockypoo &&
            Self.planRank(for: $0.minimumPlan ?? "basic") <= Self.planRank(for: accountPlan)
        }

        return availableInstruments
    }

    func fetchDailyPrices(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataPricePoint] {
        guard startDate <= endDate else {
            return []
        }

        // Preserve the exact MIC returned by Twelve Data at catalogue
        // selection time (for example XNGS rather than the broader XNAS).
        // The canonical Stockypoo exchange remains provider-neutral, but the
        // provider request must use the exact listing identifier.
        let micCode = try Self.providerMICCode(
            providerInstrumentID: instrument.providerInstrumentID,
            exchangeCode: instrument.exchangeCode
        )
        let formatter = Self.dateFormatter
        let ranges = Self.requestDateRanges(from: startDate, through: endDate)

        // Keep results keyed by session date. This also protects the importer
        // if a provider ever returns an overlapping boundary record.
        var pointsByDate: [Date: MarketDataPricePoint] = [:]

        for range in ranges {
            let response: TimeSeriesResponse = try await request(
                path: "time_series",
                queryItems: [
                    URLQueryItem(name: "symbol", value: instrument.symbol),
                    URLQueryItem(name: "mic_code", value: micCode),
                    URLQueryItem(name: "interval", value: "1day"),
                    URLQueryItem(name: "start_date", value: formatter.string(from: range.start)),
                    URLQueryItem(name: "end_date", value: formatter.string(from: range.end)),
                    URLQueryItem(name: "outputsize", value: "5000"),
                    URLQueryItem(name: "order", value: "asc"),
                    URLQueryItem(name: "adjust", value: "none")
                ]
            )

            guard let values = response.values, !values.isEmpty else {
                // A window can legitimately contain no observations (for
                // example, before an instrument began trading).
                continue
            }

            let currencyCode = MarketDataCurrencyCode.normalized(
                response.meta?.currency ?? instrument.currencyCode
            )

            for value in values {
                guard
                    let date = formatter.date(from: value.datetime),
                    let open = Self.decimal(value.open),
                    let high = Self.decimal(value.high),
                    let low = Self.decimal(value.low),
                    let close = Self.decimal(value.close)
                else {
                    throw TwelveDataError.invalidResponse
                }

                let volume: Int64
                if let rawVolume = value.volume {
                    guard let parsedVolume = Int64(rawVolume) else {
                        throw TwelveDataError.invalidResponse
                    }
                    volume = parsedVolume
                } else {
                    volume = 0
                }

                pointsByDate[date] = MarketDataPricePoint(
                    tradingDate: date,
                    openPrice: open,
                    highPrice: high,
                    lowPrice: low,
                    closePrice: close,
                    adjustedClosePrice: nil,
                    volume: volume,
                    currencyCode: currencyCode
                )
            }
        }

        guard !pointsByDate.isEmpty else {
            throw TwelveDataError.noPriceData
        }

        return pointsByDate.values.sorted {
            $0.tradingDate < $1.tradingDate
        }
    }

    /// Splits inclusive history requests into conservative ten-year windows.
    /// Daily equity data normally contains roughly 2,500 sessions per decade,
    /// leaving a wide margin below Twelve Data's 5,000-record response limit.
    /// Kept internal so the date-window behaviour can be unit tested.
    static func requestDateRanges(
        from startDate: Date,
        through endDate: Date
    ) -> [(start: Date, end: Date)] {
        guard startDate <= endDate else {
            return []
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let maximumYearsPerRequest = 10
        var ranges: [(start: Date, end: Date)] = []
        var rangeStart = calendar.startOfDay(for: startDate)

        while rangeStart <= endDate {
            guard let nextWindowStart = calendar.date(
                byAdding: .year,
                value: maximumYearsPerRequest,
                to: rangeStart
            ) else {
                ranges.append((start: rangeStart, end: endDate))
                break
            }

            let dayBeforeNextWindow = calendar.date(
                byAdding: .day,
                value: -1,
                to: nextWindowStart
            ) ?? endDate
            let rangeEnd = min(endDate, dayBeforeNextWindow)

            ranges.append((start: rangeStart, end: rangeEnd))

            guard let nextStart = calendar.date(
                byAdding: .day,
                value: 1,
                to: rangeEnd
            ), nextStart > rangeStart else {
                break
            }

            rangeStart = nextStart
        }

        return ranges
    }

    func fetchDailyIndexPrices(
        symbol: String,
        currencyCode: String,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketIndexPricePoint] {
        guard startDate <= endDate else { return [] }

        let formatter = Self.dateFormatter
        let ranges = Self.requestDateRanges(from: startDate, through: endDate)
        var pointsByDate: [Date: MarketIndexPricePoint] = [:]

        for range in ranges {
            let response: TimeSeriesResponse = try await request(
                path: "time_series",
                queryItems: [
                    URLQueryItem(name: "symbol", value: symbol),
                    URLQueryItem(name: "interval", value: "1day"),
                    URLQueryItem(name: "start_date", value: formatter.string(from: range.start)),
                    URLQueryItem(name: "end_date", value: formatter.string(from: range.end)),
                    URLQueryItem(name: "outputsize", value: "5000"),
                    URLQueryItem(name: "order", value: "asc"),
                    URLQueryItem(name: "adjust", value: "none")
                ]
            )

            guard let values = response.values else {
                throw TwelveDataError.invalidResponse
            }

            let resolvedCurrency = MarketDataCurrencyCode.normalized(
                response.meta?.currency ?? currencyCode
            )

            for value in values {
                guard let date = formatter.date(from: value.datetime),
                      let close = Self.decimal(value.close),
                      close > .zero else {
                    throw TwelveDataError.invalidResponse
                }

                pointsByDate[date] = MarketIndexPricePoint(
                    tradingDate: date,
                    indexValue: close,
                    currencyCode: resolvedCurrency
                )
            }
        }

        guard !pointsByDate.isEmpty else {
            throw TwelveDataError.noPriceData
        }

        return pointsByDate.values.sorted {
            $0.tradingDate < $1.tradingDate
        }
    }

    /// Fetches the historical FX rate for the requested date.
    /// The returned rate follows Stockypoo's convention:
    /// 1 unit of the source currency = rate units of the target currency.
    func fetchExchangeRate(
        from baseCurrencyCode: String,
        to quoteCurrencyCode: String,
        on date: Date
    ) async throws -> Decimal {
        let formatter = Self.dateFormatter
        let response: ExchangeRateResponse = try await request(
            path: "exchange_rate",
            queryItems: [
                URLQueryItem(
                    name: "symbol",
                    value: "\(baseCurrencyCode.uppercased())/\(quoteCurrencyCode.uppercased())"
                ),
                URLQueryItem(name: "date", value: formatter.string(from: date)),
                URLQueryItem(name: "dp", value: "6"),
                URLQueryItem(name: "timezone", value: "UTC")
            ]
        )

        let rate = Decimal(response.rate)
        guard rate > .zero else {
            throw TwelveDataError.invalidResponse
        }
        return rate
    }

    func fetchDividendEvents(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataDividendEvent] {
        // Dividend response mapping will be added after its current response
        // schema and available event fields have been verified against an
        // actual account response. Do not guess payment dates or event types.
        throw TwelveDataError.unsupportedEndpoint("dividends")
    }

    private func request<Response: Decodable>(
        path: String,
        queryItems: [URLQueryItem]
    ) async throws -> Response {
        guard !apiKey.isEmpty else {
            throw TwelveDataError.invalidAPIKey
        }

        var components = URLComponents(string: "https://api.twelvedata.com/\(path)")
        components?.queryItems = queryItems.isEmpty ? nil : queryItems

        guard let url = components?.url else {
            throw TwelveDataError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("apikey \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        try await ProviderRequestGate.shared.waitTurn(for: requestQuotaIdentifier)
        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TwelveDataError.invalidResponse
        }

        // Decode Twelve Data's error body before handling HTTP status codes.
        // This preserves the provider's explanation for unavailable symbols
        // and exchange/data combinations instead of showing only "HTTP 404".
        let apiError = try? JSONDecoder().decode(APIErrorResponse.self, from: data)

        if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
            throw TwelveDataError.invalidAPIKey
        }

        if httpResponse.statusCode == 429 {
            let error = MarketDataProviderError.rateLimited(
                message: TwelveDataError.rateLimitExceeded.localizedDescription,
                retryAfter: MarketDataProviderError.retryDate(from: httpResponse)
            )
            await ProviderRequestGate.shared.record(error, for: requestQuotaIdentifier)
            throw error
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            throw TwelveDataError.provider(
                message: apiError?.message
                    ?? "Twelve Data returned HTTP \(httpResponse.statusCode).",
                code: apiError?.code ?? httpResponse.statusCode
            )
        }

        if let apiError, apiError.status == "error" {
            let code = apiError.code
            if code == 401 || code == 403 {
                throw TwelveDataError.invalidAPIKey
            }
            if code == 429 || code == 400 {
                let message = apiError.message ?? "The Twelve Data request was rejected."
                if message.localizedCaseInsensitiveContains("limit") ||
                    message.localizedCaseInsensitiveContains("credits") {
                    let error = MarketDataProviderError.rateLimited(
                        message: TwelveDataError.rateLimitExceeded.localizedDescription,
                        retryAfter: MarketDataProviderError.retryDate(from: httpResponse)
                    )
                    await ProviderRequestGate.shared.record(error, for: requestQuotaIdentifier)
                    throw error
                }
            }
            throw TwelveDataError.provider(
                message: apiError.message ?? "Twelve Data reported an API error.",
                code: code
            )
        }

        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw TwelveDataError.invalidResponse
        }
    }

    private static func decimal(_ value: String?) -> Decimal? {
        guard let value else { return nil }
        return Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Uses the exact Twelve Data MIC stored when the instrument was selected.
    /// Falls back to Stockypoo's canonical exchange mapping for older records.
    private static func providerMICCode(
        providerInstrumentID: String,
        exchangeCode: String
    ) throws -> String {
        let parts = providerInstrumentID.split(separator: ":", maxSplits: 1)
        if parts.count == 2 {
            let storedMIC = String(parts[0]).uppercased()
            let storedSymbol = String(parts[1])
            if !storedMIC.isEmpty && !storedSymbol.isEmpty {
                return storedMIC
            }
        }
        return try micCode(for: exchangeCode)
    }

    /// Converts Stockypoo's canonical exchange identifier into Twelve Data's MIC.
    private static func micCode(for exchangeCode: String) throws -> String {
        switch exchangeCode.uppercased() {
        case "LSE":
            return "XLON"
        case "AIM":
            return "AIMX"
        case "NYSE":
            return "XNYS"
        case "NASDAQ":
            return "XNAS"
        case "NYSE AMERICAN":
            return "XASE"
        default:
            throw TwelveDataError.unsupportedExchange(exchangeCode)
        }
    }

    private static func micCode(forExchangeName exchange: String) -> String? {
        switch exchange.uppercased() {
        case "LSE", "LONDON STOCK EXCHANGE":
            return "XLON"
        case "AIM", "ALTERNATIVE INVESTMENT MARKET":
            return "AIMX"
        case "NYSE", "NEW YORK STOCK EXCHANGE":
            return "XNYS"
        case "NASDAQ", "NASDAQ STOCK MARKET":
            return "XNAS"
        case "NYSE AMERICAN", "NYSE AMERICAN LLC":
            return "XASE"
        default:
            return nil
        }
    }

    private static func countryName(forMIC micCode: String) -> String? {
        switch micCode.uppercased() {
        case "XLON", "AIMX":
            return "United Kingdom"
        case "XNYS", "XNAS", "XNGS", "XNMS", "XNCM", "XASE":
            return "United States"
        default:
            return nil
        }
    }

    /// Converts a MIC returned by Twelve Data into Stockypoo's canonical exchange.
    static func stockExchange(forMIC micCode: String) -> StockExchange? {
        switch micCode.uppercased() {
        case "XLON":
            return .londonStockExchange
        case "AIMX":
            return .alternativeInvestmentMarket
        case "XNYS":
            return .newYorkStockExchange
        case "XNAS", "XNGS", "XNMS", "XNCM":
            return .nasdaq
        case "XASE":
            return .nyseAmerican
        default:
            return nil
        }
    }

    fileprivate static func planRank(for plan: String) -> Int {
        switch plan.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "basic", "free":
            return 0
        case "grow":
            return 1
        case "pro":
            return 2
        case "ultra":
            return 3
        case "venture":
            return 4
        case "enterprise", "enterprise+":
            return 5
        default:
            return Int.max
        }
    }

    private static var dateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private struct SymbolSearchResponse: Decodable {
        let data: [SymbolSearchItem]?
        let status: String?
    }

    private struct SymbolSearchItem: Decodable {
        let symbol: String?
        let instrumentName: String?
        let exchange: String?
        let micCode: String?
        let country: String?
        let currency: String?
        let instrumentType: String?
        let access: SymbolAccess?

        enum CodingKeys: String, CodingKey {
            case symbol
            case instrumentName = "instrument_name"
            case name
            case exchange
            case micCode = "mic_code"
            case country
            case currency
            case instrumentType = "instrument_type"
            case type
            case access
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            symbol = try container.decodeIfPresent(String.self, forKey: .symbol)
            instrumentName = try container.decodeIfPresent(String.self, forKey: .instrumentName)
                ?? container.decodeIfPresent(String.self, forKey: .name)
            exchange = try container.decodeIfPresent(String.self, forKey: .exchange)
            micCode = try container.decodeIfPresent(String.self, forKey: .micCode)
            country = try container.decodeIfPresent(String.self, forKey: .country)
            currency = try container.decodeIfPresent(String.self, forKey: .currency)
            instrumentType = try container.decodeIfPresent(String.self, forKey: .instrumentType)
                ?? container.decodeIfPresent(String.self, forKey: .type)
            access = try container.decodeIfPresent(SymbolAccess.self, forKey: .access)
        }
    }

    private struct SymbolAccess: Decodable {
        let plan: String?
        let planBusiness: String?

        enum CodingKeys: String, CodingKey {
            case plan
            case planBusiness = "plan_business"
        }
    }

    private struct ExchangeRateResponse: Decodable {
        let symbol: String
        let rate: Double
        let timestamp: Int64
    }

    private struct APIErrorResponse: Decodable {
        let status: String?
        let code: Int?
        let message: String?
    }

    private struct APIUsageResponse: Decodable {
        let currentUsage: Int?
        let planLimit: Int?
        let planCategory: String?

        enum CodingKeys: String, CodingKey {
            case currentUsage = "current_usage"
            case planLimit = "plan_limit"
            case planCategory = "plan_category"
        }
    }

    private struct TimeSeriesResponse: Decodable {
        let meta: Metadata?
        let values: [TimeSeriesValue]?

        struct Metadata: Decodable {
            let currency: String?
        }

        struct TimeSeriesValue: Decodable {
            let datetime: String
            let open: String?
            let high: String?
            let low: String?
            let close: String?
            let volume: String?
        }
    }
}
