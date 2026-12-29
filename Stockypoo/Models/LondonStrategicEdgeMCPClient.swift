import Foundation

/// Corporate actions for one instrument, as returned by London Strategic Edge.
struct LondonStrategicEdgeCorporateActions {
    let dividends: [MarketDataDividendEvent]
    let splits: [MarketDataStockSplitEvent]
}

/// Streamable HTTP client for London Strategic Edge MCP corporate actions.
/// Prices, FX and instrument catalogue data continue to use the existing REST API.
struct LondonStrategicEdgeMCPClient {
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

        let allActions = try await cachedCorporateActions(for: instrument)

        let lowerBound = UTCDateBoundary.startOfDay(for: startDate)
        let upperBound = UTCDateBoundary.startOfDay(for: endDate)

        let dividends = allActions.dividends.filter { dividend in
            dividend.exDate >= lowerBound && dividend.exDate <= upperBound
        }
        let splits = allActions.splits.filter { split in
            split.effectiveDate >= lowerBound && split.effectiveDate <= upperBound
        }
        return (dividends, splits)
    }

    // MARK: - Fetching

    private func cachedCorporateActions(
        for instrument: MarketDataInstrument
    ) async throws -> LondonStrategicEdgeCorporateActions {
        let cacheKey = "\(apiKey)|\(market(for: instrument))|\(instrument.symbol.uppercased())"

        if let cached = await Self.cache.value(for: cacheKey) {
            return cached
        }

        let fetched = try await fetchCorporateActions(for: instrument)
        await Self.cache.store(fetched, for: cacheKey)
        return fetched
    }

    private func fetchCorporateActions(
        for instrument: MarketDataInstrument
    ) async throws -> LondonStrategicEdgeCorporateActions {
        let mcp = LondonStrategicEdgeMCPSession(apiKey: apiKey, urlSession: session)
        try await mcp.initialize()

        let symbol = try await exactSymbol(for: instrument, using: mcp)

        let response = try await mcp.callTool(
            "get_corporate_actions",
            arguments: [
                "market": market(for: instrument),
                "symbol": symbol,
                "max_dividends": 500
            ]
        )
        return try LondonStrategicEdgeCorporateActionsParser.parse(response)
    }

    /// Maps Stockypoo country codes to London Strategic Edge MCP markets.
    private func market(for instrument: MarketDataInstrument) -> String {
        switch instrument.exchangeCode.uppercased() {
        case StockExchange.londonStockExchange.rawValue,
             StockExchange.alternativeInvestmentMarket.rawValue:
            return "uk_stocks"
        case StockExchange.newYorkStockExchange.rawValue,
             StockExchange.nasdaq.rawValue,
             StockExchange.nyseAmerican.rawValue:
            return "us_stocks"
        default:
            // Fall back to the instrument's quoted currency for supported
            // listings whose exchange identifier is not canonical.
            return MarketDataCurrencyCode.normalized(instrument.currencyCode) == CurrencyCode.usd
                ? "us_stocks"
                : "uk_stocks"
        }
    }

    /// Returns the symbol exactly as the provider spells it.
    private func exactSymbol(
        for instrument: MarketDataInstrument,
        using mcp: LondonStrategicEdgeMCPSession
    ) async throws -> String {
        let search = try await mcp.callTool(
            "search_instruments",
            arguments: ["market": market(for: instrument), "query": instrument.symbol, "limit": 20]
        )

        guard let instruments = search["instruments"] as? [[String: Any]] else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The search_instruments response did not contain an instruments array. Keys: \(search.keys.sorted().joined(separator: ", "))."
            )
        }

        let match = instruments.first { candidate in
            let candidateSymbol = candidate["symbol"] as? String
            return candidateSymbol?.caseInsensitiveCompare(instrument.symbol) == .orderedSame
        }
        guard let match, let symbol = match["symbol"] as? String else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The MCP instrument search returned no exact match for \(instrument.symbol)."
            )
        }
        guard let pairID = match["pair_id"] as? NSNumber, pairID.int64Value > 0 else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The MCP instrument match for \(instrument.symbol) did not contain a valid pair_id."
            )
        }
        return symbol
    }
}

// MARK: - Cache

private actor CorporateActionsCache {
    private struct Entry {
        let actions: LondonStrategicEdgeCorporateActions
        let expiresAt: Date
    }

    private static let lifetime: TimeInterval = 15 * 60
    private var entries: [String: Entry] = [:]

    func value(for key: String, now: Date = Date()) -> LondonStrategicEdgeCorporateActions? {
        guard let entry = entries[key], entry.expiresAt > now else {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.actions
    }

    func store(_ actions: LondonStrategicEdgeCorporateActions, for key: String, now: Date = Date()) {
        entries[key] = Entry(actions: actions, expiresAt: now.addingTimeInterval(Self.lifetime))
    }
}
