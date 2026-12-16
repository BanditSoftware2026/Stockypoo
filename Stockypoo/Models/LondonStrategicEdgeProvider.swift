import Foundation

enum LondonStrategicEdgeError: LocalizedError {
    case invalidAPIKey
    case invalidURL
    case invalidResponse
    case accessDenied(String)
    case rateLimitExceeded
    case noPriceData
    case noExchangeRateData
    case unsupportedEndpoint(String)
    case httpStatus(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidAPIKey: return "Enter your London Strategic Edge API key in Provider Settings."
        case .invalidURL: return "Stockypoo could not create the London Strategic Edge request."
        case .invalidResponse: return "London Strategic Edge returned data Stockypoo could not understand."
        case .accessDenied(let message): return message
        case .rateLimitExceeded: return "The London Strategic Edge API limit has been reached. Please try again later."
        case .noPriceData: return "London Strategic Edge returned no daily prices for this instrument and date range."
        case .noExchangeRateData: return "London Strategic Edge returned no daily FX rates for this date range."
        case .unsupportedEndpoint(let endpoint): return "London Strategic Edge \(endpoint) data has not yet been integrated."
        case .httpStatus(let status, let message): return "London Strategic Edge returned HTTP \(status): \(message)"
        }
    }
}

struct LondonStrategicEdgeInstrument: Identifiable, Equatable {
    let symbol: String
    let name: String
    let pairID: Int64
    let isActive: Bool

    var id: String { String(pairID) }
    var exchangeCode: String { StockExchange.londonStockExchange.rawValue }
    var countryCode: String { CountryCode.unitedKingdom.rawValue }
    var currencyCode: String { "GBX" }
    var assetType: AssetType { .stock }
    var providerInstrumentID: String { String(pairID) }
}

/// London Strategic Edge adapter for UK shares and daily candles.
/// London prices are quoted in pence and are represented internally as GBX.
struct LondonStrategicEdgeProvider: MarketDataProvider, MarketDataExchangeRateProvider, MarketIndexDataProvider {
    let identifier = "london-strategic-edge"

    private let apiKey: String
    private let session: URLSession
    private let baseURL = "https://download.londonstrategicedge.com"

    init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    func testConnection() async throws -> String {
        let usage: UsageResponse = try await request(path: "/v3/usage", queryItems: [])
        guard usage.markets?.contains("uk_stocks") == true else {
            throw LondonStrategicEdgeError.accessDenied(
                "The connected London Strategic Edge key does not currently include UK shares."
            )
        }
        return "Connected to London Strategic Edge. UK shares are available on the \(usage.plan ?? "current") plan."
    }

    func searchInstruments(matching query: String) async throws -> [LondonStrategicEdgeInstrument] {
        let cleanedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedQuery.isEmpty else { return [] }

        let response: PairSearchResponse = try await request(
            path: "/v3/pairs",
            queryItems: [
                URLQueryItem(name: "market", value: "uk_stocks"),
                URLQueryItem(name: "q", value: cleanedQuery),
                URLQueryItem(name: "limit", value: "50")
            ]
        )

        return (response.pairs ?? []).compactMap { pair in
            guard
                let symbol = pair.symbol?.trimmingCharacters(in: .whitespacesAndNewlines),
                !symbol.isEmpty,
                let name = pair.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                !name.isEmpty,
                let pairID = pair.pairID
            else { return nil }

            return LondonStrategicEdgeInstrument(
                symbol: symbol,
                name: name,
                pairID: pairID,
                isActive: pair.active ?? true
            )
        }
    }

    func fetchDailyPrices(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataPricePoint] {
        guard startDate <= endDate else { return [] }

        let requestDateFormatter = Self.londonDateFormatter
        let data = try await requestData(
            path: "/v3/export",
            queryItems: [
                URLQueryItem(name: "market", value: "uk_stocks"),
                URLQueryItem(name: "pair_id", value: instrument.providerInstrumentID),
                URLQueryItem(name: "timeframe", value: "1d"),
                URLQueryItem(name: "from", value: requestDateFormatter.string(from: startDate)),
                URLQueryItem(name: "to", value: requestDateFormatter.string(from: endDate)),
                URLQueryItem(name: "format", value: "csv"),
                URLQueryItem(name: "adjusted", value: "1")
            ]
        )

        guard let csv = String(data: data, encoding: .utf8) else {
            throw LondonStrategicEdgeError.invalidResponse
        }

        let rows = Self.parseCSV(csv)
        guard let header = rows.first else { throw LondonStrategicEdgeError.noPriceData }
        let columns = Dictionary(uniqueKeysWithValues: header.enumerated().map {
            ($0.element.lowercased(), $0.offset)
        })

        guard
            let dateIndex = columns["date"],
            let openIndex = columns["open"],
            let highIndex = columns["high"],
            let lowIndex = columns["low"],
            let closeIndex = columns["close"]
        else { throw LondonStrategicEdgeError.invalidResponse }

        var points: [MarketDataPricePoint] = []
        for row in rows.dropFirst() {
            guard
                row.indices.contains(dateIndex),
                row.indices.contains(openIndex),
                row.indices.contains(highIndex),
                row.indices.contains(lowIndex),
                row.indices.contains(closeIndex),
                let date = Self.utcDateFormatter.date(from: row[dateIndex]),
                let open = Decimal(string: row[openIndex], locale: Locale(identifier: "en_US_POSIX")),
                let high = Decimal(string: row[highIndex], locale: Locale(identifier: "en_US_POSIX")),
                let low = Decimal(string: row[lowIndex], locale: Locale(identifier: "en_US_POSIX")),
                let close = Decimal(string: row[closeIndex], locale: Locale(identifier: "en_US_POSIX"))
            else { continue }

            let volume = columns["volume"].flatMap { row.indices.contains($0) ? Int64(row[$0]) : nil } ?? 0
            points.append(MarketDataPricePoint(
                tradingDate: date,
                openPrice: open,
                highPrice: high,
                lowPrice: low,
                closePrice: close,
                adjustedClosePrice: nil,
                volume: volume,
                currencyCode: "GBX"
            ))
        }

        guard !points.isEmpty else { throw LondonStrategicEdgeError.noPriceData }
        return points.sorted { $0.tradingDate < $1.tradingDate }
    }

    /// Downloads daily index candles from LSE's dedicated indices market.
    /// The provider symbol identifies either a price or total-return index.
    func fetchDailyIndexPrices(
        symbol: String,
        currencyCode: String,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketIndexPricePoint] {
        guard startDate <= endDate else { return [] }

        let data = try await requestData(
            path: "/v3/export",
            queryItems: [
                URLQueryItem(name: "market", value: "indices"),
                URLQueryItem(name: "symbol", value: symbol),
                URLQueryItem(name: "timeframe", value: "1d"),
                URLQueryItem(name: "from", value: Self.utcDateFormatter.string(from: startDate)),
                URLQueryItem(name: "to", value: Self.utcDateFormatter.string(from: endDate)),
                URLQueryItem(name: "format", value: "csv")
            ]
        )

        guard let csv = String(data: data, encoding: .utf8) else {
            throw LondonStrategicEdgeError.invalidResponse
        }

        let points = Self.parseIndexCSV(csv, currencyCode: currencyCode)
        guard !points.isEmpty else {
            throw LondonStrategicEdgeError.noPriceData
        }
        return points
    }

    /// Downloads daily GBP/USD candles and stores their reciprocal as USD/GBP.
    /// LSE publishes GBP_USD as USD per GBP; Stockypoo stores one USD in GBP.
    func fetchDailyExchangeRates(
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataExchangeRatePoint] {
        guard startDate <= endDate else { return [] }

        let data = try await requestData(
            path: "/v3/export",
            queryItems: [
                URLQueryItem(name: "market", value: "forex"),
                URLQueryItem(name: "symbol", value: "GBP_USD"),
                URLQueryItem(name: "timeframe", value: "1d"),
                URLQueryItem(name: "from", value: Self.utcDateFormatter.string(from: startDate)),
                URLQueryItem(name: "to", value: Self.utcDateFormatter.string(from: endDate)),
                URLQueryItem(name: "format", value: "csv")
            ]
        )

        guard let csv = String(data: data, encoding: .utf8) else {
            throw LondonStrategicEdgeError.invalidResponse
        }

        let points = Self.parseForexCSV(csv).filter { point in
            point.rateDate >= Self.utcStartOfDay(for: startDate)
                && point.rateDate <= Self.utcStartOfDay(for: endDate)
        }
        guard !points.isEmpty else {
            throw LondonStrategicEdgeError.noExchangeRateData
        }
        return points
    }

    /// Parses daily index exports. LSE's index export uses UTC candle
    /// timestamps and may omit the separate date column.
    static func parseIndexCSV(
        _ text: String,
        currencyCode: String
    ) -> [MarketIndexPricePoint] {
        let rows = Self.parseCSV(text)
        guard let header = rows.first else { return [] }
        let columns = Dictionary(uniqueKeysWithValues: header.enumerated().map {
            ($0.element.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\"", with: "")
                .lowercased(), $0.offset)
        })

        guard let closeIndex = columns["close"] else { return [] }
        let dateIndex = columns["date"]
        let timeIndex = columns["time"]
        guard dateIndex != nil || timeIndex != nil else { return [] }

        var points: [MarketIndexPricePoint] = []

        for row in rows.dropFirst() {
            guard row.indices.contains(closeIndex),
                  let close = Decimal(
                    string: row[closeIndex],
                    locale: Locale(identifier: "en_US_POSIX")
                  ),
                  close > .zero else {
                continue
            }

            let explicitDate = dateIndex.flatMap { index -> Date? in
                guard row.indices.contains(index) else { return nil }
                return Self.utcDateFormatter.date(from: row[index])
            }
            let timestampDate = timeIndex.flatMap { index -> Date? in
                guard row.indices.contains(index) else { return nil }
                return Self.indexTimestampFormatter.date(from: row[index])
            }

            guard let date = explicitDate ?? timestampDate else { continue }

            points.append(
                MarketIndexPricePoint(
                    tradingDate: Self.utcStartOfDay(for: date),
                    indexValue: close,
                    currencyCode: MarketDataCurrencyCode.normalized(currencyCode)
                )
            )
        }

        return points.sorted { $0.tradingDate < $1.tradingDate }
    }

    /// LSE's daily Forex export timestamps each candle at the start of its
    /// New York trading day (the UTC evening before the session date). When
    /// the CSV has no explicit date column, the session date is the next UTC day.
    static func parseForexCSV(_ text: String) -> [MarketDataExchangeRatePoint] {
        let rows = Self.parseCSV(text)
        guard let header = rows.first else { return [] }
        let columns = Dictionary(uniqueKeysWithValues: header.enumerated().map {
            ($0.element.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\"", with: "")
                .lowercased(), $0.offset)
        })

        guard let closeIndex = columns["close"] else { return [] }
        let dateIndex = columns["date"]
        let timeIndex = columns["time"]
        var points: [MarketDataExchangeRatePoint] = []

        for row in rows.dropFirst() {
            guard row.indices.contains(closeIndex),
                  let gbpUSD = Decimal(
                    string: row[closeIndex],
                    locale: Locale(identifier: "en_US_POSIX")
                  ),
                  gbpUSD > .zero else {
                continue
            }

            let explicitDate = dateIndex.flatMap { index in
                row.indices.contains(index)
                    ? Self.utcDateFormatter.date(from: row[index])
                    : nil
            }
            let timestampDate = timeIndex.flatMap { index -> Date? in
                guard row.indices.contains(index),
                      let timestamp = Self.forexTimestampFormatter.date(from: row[index]) else {
                    return nil
                }
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(secondsFromGMT: 0)!
                return calendar.date(byAdding: .day, value: 1, to: timestamp)
                    .map { calendar.startOfDay(for: $0) }
            }

            guard let rateDate = explicitDate ?? timestampDate else { continue }
            points.append(MarketDataExchangeRatePoint(
                rateDate: Self.utcStartOfDay(for: rateDate),
                baseCurrencyCode: "USD",
                quoteCurrencyCode: "GBP",
                rate: Decimal(1) / gbpUSD
            ))
        }

        return points.sorted { $0.rateDate < $1.rateDate }
    }

    func fetchDividendEvents(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataDividendEvent] {
        throw LondonStrategicEdgeError.unsupportedEndpoint("dividend reference")
    }

    private func request<Response: Decodable>(
        path: String,
        queryItems: [URLQueryItem]
    ) async throws -> Response {
        let data = try await requestData(path: path, queryItems: queryItems)
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw LondonStrategicEdgeError.invalidResponse
        }
    }

    private func requestData(path: String, queryItems: [URLQueryItem]) async throws -> Data {
        guard !apiKey.isEmpty else { throw LondonStrategicEdgeError.invalidAPIKey }
        var components = URLComponents(string: baseURL + path)
        components?.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components?.url else { throw LondonStrategicEdgeError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.setValue("application/json, text/csv", forHTTPHeaderField: "Accept")

        try await ProviderRequestGate.shared.waitTurn(for: requestQuotaIdentifier)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LondonStrategicEdgeError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw LondonStrategicEdgeError.invalidAPIKey }
            if http.statusCode == 429 {
                let error = MarketDataProviderError.rateLimited(
                    message: LondonStrategicEdgeError.rateLimitExceeded.localizedDescription,
                    retryAfter: MarketDataProviderError.retryDate(from: http)
                )
                await ProviderRequestGate.shared.record(error, for: requestQuotaIdentifier)
                throw error
            }
            throw LondonStrategicEdgeError.httpStatus(
                http.statusCode,
                String(data: data, encoding: .utf8) ?? "Request failed."
            )
        }
        return data
    }

    static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        let chars = Array(text)
        var index = 0

        while index < chars.count {
            let char = chars[index]
            if char == "\"" {
                if quoted, index + 1 < chars.count, chars[index + 1] == "\"" {
                    field.append("\"")
                    index += 1
                } else {
                    quoted.toggle()
                }
            } else if char == ",", !quoted {
                row.append(field)
                field = ""
            } else if (char == "\n" || char == "\r" || char == "\r\n"), !quoted {
                if char == "\r", index + 1 < chars.count, chars[index + 1] == "\n" { index += 1 }
                row.append(field)
                if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
                row = []
                field = ""
            } else {
                field.append(char)
            }
            index += 1
        }

        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }

    private static let londonDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "Europe/London")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func utcStartOfDay(for date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.startOfDay(for: date)
    }

    private static let indexTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static let forexTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static let utcDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private struct UsageResponse: Decodable {
        let plan: String?
        let markets: [String]?
    }

    private struct PairSearchResponse: Decodable {
        let pairs: [Pair]?
    }

    private struct Pair: Decodable {
        let active: Bool?
        let name: String?
        let pairID: Int64?
        let symbol: String?

        enum CodingKeys: String, CodingKey {
            case active
            case name
            case pairID = "pair_id"
            case symbol
        }
    }
}
