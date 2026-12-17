import Foundation

/// Small Streamable HTTP client for the London Strategic Edge MCP endpoint.
/// The MCP server is used only for UK corporate actions; the existing REST
/// adapter continues to supply prices, FX and instrument catalogue data.
struct LondonStrategicEdgeMCPClient {
    private static let endpoint = URL(string: "https://mcp.londonstrategicedge.com/mcp")!
    private static let protocolVersion = "2025-03-26"
    private static let requestGate = ProviderRequestGate(minimumInterval: 1.05)

    private let apiKey: String
    private let session: URLSession

    init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    func corporateActions(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> (dividends: [MarketDataDividendEvent], splits: [MarketDataStockSplitEvent]) {
        guard !apiKey.isEmpty else { throw LondonStrategicEdgeError.invalidAPIKey }
        guard startDate <= endDate else { return ([], []) }

        var sessionID: String?
        _ = try await send(
            method: "initialize",
            id: 1,
            params: [
                "protocolVersion": Self.protocolVersion,
                "capabilities": [String: Any](),
                "clientInfo": ["name": "Stockypoo", "version": "1.0"]
            ],
            sessionID: &sessionID
        )

        _ = try await send(
            method: "notifications/initialized",
            id: nil,
            params: nil,
            sessionID: &sessionID
        )

        let search = try await callTool(
            "search_instruments",
            arguments: [
                "market": "uk_stocks",
                "query": instrument.symbol,
                "limit": 20
            ],
            id: 2,
            sessionID: &sessionID
        )

        guard let instruments = search["instruments"] as? [[String: Any]],
              let match = instruments.first(where: {
                  ($0["symbol"] as? String)?.caseInsensitiveCompare(instrument.symbol) == .orderedSame
              }),
              let exactSymbol = match["symbol"] as? String,
              let pairID = match["pair_id"] as? NSNumber,
              pairID.int64Value > 0 else {
            throw LondonStrategicEdgeError.invalidResponse
        }

        let actions = try await callTool(
            "get_corporate_actions",
            arguments: [
                "market": "uk_stocks",
                "symbol": exactSymbol,
                "max_dividends": 500
            ],
            id: 3,
            sessionID: &sessionID
        )

        let dividendsObject = actions["dividends"] as? [String: Any]
        guard let dividendStatus = dividendsObject?["status"] as? String,
              dividendStatus == "ok",
              let unit = dividendsObject?["unit"] as? String,
              let dividendRows = dividendsObject?["rows"] as? [[String: Any]],
              let splitRows = actions["splits"] as? [[String: Any]] else {
            throw LondonStrategicEdgeError.invalidResponse
        }

        let currencyCode = MarketDataCurrencyCode.normalized(unit)
        let lowerBound = UTCDateBoundary.startOfDay(for: startDate)
        let upperBound = UTCDateBoundary.startOfDay(for: endDate)

        let dividends = try dividendRows.compactMap { row -> MarketDataDividendEvent? in
            guard let exDate = Self.date(row["ex_date"]),
                  exDate >= lowerBound, exDate <= upperBound else {
                return nil
            }
            guard let amount = Self.decimal(row["amount"]), amount > .zero else {
                return nil
            }

            return MarketDataDividendEvent(
                exDate: exDate,
                amountPerShare: amount,
                currencyCode: currencyCode,
                paymentDate: Self.date(row["payment_date"]),
                recordDate: Self.date(row["record_date"]),
                // Special cash dividends are still payable cash dividends.
                eventTypeRawValue: "cash"
            )
        }.sorted { $0.exDate < $1.exDate }

        let splits = try splitRows.compactMap { row -> MarketDataStockSplitEvent? in
            guard let effectiveDate = Self.date(row["date"]),
                  effectiveDate >= lowerBound, effectiveDate <= upperBound,
                  let volumeFactor = Self.decimal(row["volume_factor"]),
                  volumeFactor > .zero, volumeFactor != .one else {
                return nil
            }

            // MCP reports the share-count multiplier. Stockypoo stores the
            // same economic ratio as new shares / old shares. This also covers
            // bonus issues, whose volume_factor represents the additional shares.
            return MarketDataStockSplitEvent(
                effectiveDate: effectiveDate,
                numerator: volumeFactor,
                denominator: .one
            )
        }.sorted { $0.effectiveDate < $1.effectiveDate }

        return (dividends, splits)
    }

    private func callTool(
        _ name: String,
        arguments: [String: Any],
        id: Int,
        sessionID: inout String?
    ) async throws -> [String: Any] {
        let response = try await send(
            method: "tools/call",
            id: id,
            params: ["name": name, "arguments": arguments],
            sessionID: &sessionID
        )

        guard let result = response["result"] as? [String: Any],
              (result["isError"] as? Bool) != true else {
            throw LondonStrategicEdgeError.invalidResponse
        }

        if let structured = result["structuredContent"] as? [String: Any] {
            return structured
        }

        guard let content = result["content"] as? [[String: Any]],
              let text = content.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let data = text.data(using: .utf8),
              let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LondonStrategicEdgeError.invalidResponse
        }
        return decoded
    }

    private func send(
        method: String,
        id: Int?,
        params: [String: Any]?,
        sessionID: inout String?
    ) async throws -> [String: Any] {
        try Task.checkCancellation()
        await Self.requestGate.waitTurn(for: "london-strategic-edge-mcp")

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(Self.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        if let sessionID {
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        }

        var message: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if let id { message["id"] = id }
        if let params { message["params"] = params }
        request.httpBody = try JSONSerialization.data(withJSONObject: message)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LondonStrategicEdgeError.invalidResponse
        }

        if let returnedSession = http.value(forHTTPHeaderField: "Mcp-Session-Id") {
            sessionID = returnedSession
        }

        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 {
                throw LondonStrategicEdgeError.invalidAPIKey
            }
            if http.statusCode == 429 {
                let error = MarketDataProviderError.rateLimited(
                    message: LondonStrategicEdgeError.rateLimitExceeded.localizedDescription,
                    retryAfter: MarketDataProviderError.retryDate(from: http)
                )
                await Self.requestGate.record(error, for: "london-strategic-edge-mcp")
                throw error
            }
            throw LondonStrategicEdgeError.httpStatus(
                http.statusCode,
                String(data: data, encoding: .utf8) ?? "MCP request failed."
            )
        }

        // The initialized notification is a one-way notification and commonly
        // receives HTTP 202 with an empty body.
        guard !data.isEmpty else { return [:] }

        let payload: Data
        if let body = String(data: data, encoding: .utf8),
           body.contains("data:") {
            let dataLines = body.components(separatedBy: .newlines)
                .filter { $0.hasPrefix("data:") }
                .map { String($0.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
            guard let jsonLine = dataLines.last,
                  let eventData = jsonLine.data(using: .utf8) else {
                throw LondonStrategicEdgeError.invalidResponse
            }
            payload = eventData
        } else {
            payload = data
        }

        guard let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            throw LondonStrategicEdgeError.invalidResponse
        }
        if object["error"] != nil {
            throw LondonStrategicEdgeError.invalidResponse
        }
        return object
    }

    private static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return dateFormatter.date(from: text)
    }

    private static func decimal(_ value: Any?) -> Decimal? {
        guard let number = value as? NSNumber else { return nil }
        return Decimal(string: number.stringValue, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }()
}
