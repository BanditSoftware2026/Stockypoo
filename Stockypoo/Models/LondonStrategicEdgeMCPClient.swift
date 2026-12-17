import Foundation

/// Streamable HTTP client for London Strategic Edge MCP corporate actions.
/// Prices, FX and instrument catalogue data continue to use the existing REST API.
struct LondonStrategicEdgeMCPClient {
    private static let endpoint = URL(string: "https://mcp.londonstrategicedge.com/mcp")!
    private static let protocolVersion = "2025-03-26"
    private static let requestGate = ProviderRequestGate(minimumInterval: 1.05)
    private static let cache = CorporateActionsCache()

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

        let cacheKey = "\(apiKey)|\(instrument.symbol.uppercased())"
        let allActions: CachedCorporateActions

        if let cached = await Self.cache.value(for: cacheKey) {
            allActions = cached
        } else {
            allActions = try await fetchAllCorporateActions(for: instrument)
            await Self.cache.store(allActions, for: cacheKey)
        }

        let lowerBound = UTCDateBoundary.startOfDay(for: startDate)
        let upperBound = UTCDateBoundary.startOfDay(for: endDate)
        return (
            allActions.dividends.filter { $0.exDate >= lowerBound && $0.exDate <= upperBound },
            allActions.splits.filter { $0.effectiveDate >= lowerBound && $0.effectiveDate <= upperBound }
        )
    }

    private func fetchAllCorporateActions(
        for instrument: MarketDataInstrument
    ) async throws -> CachedCorporateActions {
        let state = MCPSessionState()
        _ = try await send(
            method: "initialize",
            id: 1,
            params: [
                "protocolVersion": Self.protocolVersion,
                "capabilities": [String: Any](),
                "clientInfo": ["name": "Stockypoo", "version": "1.0"]
            ],
            state: state
        )
        _ = try await send(
            method: "notifications/initialized",
            id: nil,
            params: nil,
            state: state
        )

        let search = try await callTool(
            "search_instruments",
            arguments: ["market": "uk_stocks", "query": instrument.symbol, "limit": 20],
            id: 2,
            state: state
        )

        guard let instruments = search["instruments"] as? [[String: Any]] else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The search_instruments response did not contain an instruments array. Keys: \(search.keys.sorted().joined(separator: ", "))."
            )
        }
        guard let match = instruments.first(where: {
            ($0["symbol"] as? String)?.caseInsensitiveCompare(instrument.symbol) == .orderedSame
        }), let exactSymbol = match["symbol"] as? String else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The MCP instrument search returned no exact match for \(instrument.symbol)."
            )
        }
        guard let pairID = match["pair_id"] as? NSNumber, pairID.int64Value > 0 else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The MCP instrument match for \(instrument.symbol) did not contain a valid pair_id."
            )
        }

        let actions = try await callTool(
            "get_corporate_actions",
            arguments: [
                "market": "uk_stocks",
                "symbol": exactSymbol,
                "max_dividends": 500
            ],
            id: 3,
            state: state
        )

        guard let dividendData = actions["dividends"] as? [String: Any] else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "get_corporate_actions did not contain a dividends object. Keys: \(actions.keys.sorted().joined(separator: ", "))."
            )
        }
        guard dividendData["status"] as? String == "ok" else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The MCP dividend catalogue status was not ok: \(String(describing: dividendData["status"]))."
            )
        }
        guard let unit = dividendData["unit"] as? String,
              let dividendRows = dividendData["rows"] as? [[String: Any]] else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The MCP dividend catalogue was missing its unit or rows array."
            )
        }
        guard let splitRows = actions["splits"] as? [[String: Any]] else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The MCP corporate-actions response was missing its splits array."
            )
        }

        let currencyCode = MarketDataCurrencyCode.normalized(unit)
        let dividends = dividendRows.compactMap { row -> MarketDataDividendEvent? in
            guard let exDate = Self.date(row["ex_date"]),
                  let amount = Self.decimal(row["amount"]), amount > .zero else {
                return nil
            }
            return MarketDataDividendEvent(
                exDate: exDate,
                amountPerShare: amount,
                currencyCode: currencyCode,
                paymentDate: Self.date(row["payment_date"]),
                recordDate: Self.date(row["record_date"]),
                // Special dividends remain cash events for payment processing.
                eventTypeRawValue: "cash"
            )
        }.sorted { $0.exDate < $1.exDate }

        let splits = splitRows.compactMap { row -> MarketDataStockSplitEvent? in
            guard let effectiveDate = Self.date(row["date"]),
                  let volumeFactor = Self.decimal(row["volume_factor"]),
                  volumeFactor > .zero, volumeFactor != Decimal(1) else {
                return nil
            }
            // The volume factor is the new-share / old-share multiplier.
            // It also represents the additional shares in a bonus issue.
            return MarketDataStockSplitEvent(
                effectiveDate: effectiveDate,
                numerator: volumeFactor,
                denominator: Decimal(1)
            )
        }.sorted { $0.effectiveDate < $1.effectiveDate }

        return CachedCorporateActions(dividends: dividends, splits: splits)
    }

    private func callTool(
        _ name: String,
        arguments: [String: Any],
        id: Int,
        state: MCPSessionState
    ) async throws -> [String: Any] {
        let response = try await send(
            method: "tools/call",
            id: id,
            params: ["name": name, "arguments": arguments],
            state: state
        )
        guard let result = response["result"] as? [String: Any] else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "MCP tools/call \(name) returned no result object. Keys: \(response.keys.sorted().joined(separator: ", "))."
            )
        }
        if (result["isError"] as? Bool) == true {
            let message = (result["content"] as? [[String: Any]])?
                .compactMap { $0["text"] as? String }.joined(separator: " ")
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "MCP tool \(name) reported an error: \(message ?? "No detail supplied.")"
            )
        }
        if let structured = result["structuredContent"] as? [String: Any] {
            return structured
        }
        guard let content = result["content"] as? [[String: Any]],
              let text = content.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let data = text.data(using: .utf8),
              let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "MCP tool \(name) did not return a JSON object in structuredContent or text content."
            )
        }
        return decoded
    }

    private func send(
        method: String,
        id: Int?,
        params: [String: Any]?,
        state: MCPSessionState
    ) async throws -> [String: Any] {
        try Task.checkCancellation()
        try await Self.requestGate.waitTurn(for: "london-strategic-edge-mcp")

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(Self.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        if let sessionID = state.sessionID {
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
            state.sessionID = returnedSession
        }

        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw LondonStrategicEdgeError.invalidAPIKey }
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

        // MCP Streamable HTTP may return either application/json or an
        // event-stream. Notifications are one-way and may return an empty 202.
        guard !data.isEmpty else { return [:] }

        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? "unknown"
        let body = String(data: data, encoding: .utf8) ?? ""
        let isEventStream = contentType.localizedCaseInsensitiveContains("text/event-stream")
            || body.split(whereSeparator: \\.isNewline).contains {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("data:")
            }

        let payload: Data
        if isEventStream {
            let dataLines = body
                .components(separatedBy: .newlines)
                .compactMap { line -> String? in
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard trimmed.hasPrefix("data:") else { return nil }
                    return String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                }

            guard !dataLines.isEmpty else {
                let preview = String(body.prefix(500))
                throw LondonStrategicEdgeError.invalidMCPResponse(
                    "The MCP \(method) event-stream response had no data field (HTTP \(http.statusCode), Content-Type: \(contentType)). Response: \(preview)"
                )
            }
            let eventText = dataLines.joined(separator: "\\n")
            guard let eventData = eventText.data(using: .utf8) else {
                throw LondonStrategicEdgeError.invalidMCPResponse(
                    "The MCP \(method) event-stream data could not be decoded as UTF-8."
                )
            }
            payload = eventData
        } else {
            payload = data
        }

        guard let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            let preview = String(data: payload, encoding: .utf8).map { String($0.prefix(500)) } ?? "<non-UTF8 response>"
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The MCP \(method) response was not a JSON-RPC object (HTTP \(http.statusCode), Content-Type: \(contentType)). Response: \(preview)"
            )
        }
        if let error = object["error"] {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The MCP \(method) JSON-RPC error was: \(error)."
            )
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

private final class MCPSessionState {
    var sessionID: String?
}

private struct CachedCorporateActions {
    let dividends: [MarketDataDividendEvent]
    let splits: [MarketDataStockSplitEvent]
}

private actor CorporateActionsCache {
    private struct Entry {
        let actions: CachedCorporateActions
        let expiresAt: Date
    }

    private var entries: [String: Entry] = [:]

    func value(for key: String, now: Date = Date()) -> CachedCorporateActions? {
        guard let entry = entries[key], entry.expiresAt > now else {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.actions
    }

    func store(_ actions: CachedCorporateActions, for key: String, now: Date = Date()) {
        entries[key] = Entry(actions: actions, expiresAt: now.addingTimeInterval(15 * 60))
    }
}
