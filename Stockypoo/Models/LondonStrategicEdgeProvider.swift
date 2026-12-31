import Foundation

/// Caches the account's REST history boundary for the lifetime of the process.
private actor RESTHistoryBoundaryCache {
    private var cached: Date?
    private var hasLoaded = false

    func value() -> Date?? {
        hasLoaded ? .some(cached) : nil
    }

    func store(_ date: Date?) {
        cached = date
        hasLoaded = true
    }
}

// MARK: - Errors

enum LondonStrategicEdgeError: LocalizedError {
    case invalidAPIKey
    case invalidURL
    case invalidResponse
    case invalidMCPResponse(String)
    case accessDenied(String)
    case rateLimitExceeded
    case noPriceData
    case noExchangeRateData
    case unsupportedEndpoint(String)
    case httpStatus(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidAPIKey:
            return "Enter your London Strategic Edge API key in Provider Settings."
        case .invalidURL:
            return "Stockypoo could not create the London Strategic Edge request."
        case .invalidResponse:
            return "London Strategic Edge returned data Stockypoo could not understand."
        case .invalidMCPResponse(let message):
            return "London Strategic Edge MCP: \(message)"
        case .accessDenied(let message):
            return message
        case .rateLimitExceeded:
            return "The London Strategic Edge API limit has been reached. Please try again later."
        case .noPriceData:
            return "London Strategic Edge returned no daily prices for this instrument and date range."
        case .noExchangeRateData:
            return "London Strategic Edge returned no daily FX rates for this date range."
        case .unsupportedEndpoint(let endpoint):
            return "London Strategic Edge \(endpoint) data has not yet been integrated."
        case .httpStatus(let status, let message):
            return "London Strategic Edge returned HTTP \(status): \(message)"
        }
    }
}

// MARK: - Instrument

struct LondonStrategicEdgeInstrument: Identifiable, Equatable {
    let symbol: String
    let name: String
    let pairID: Int64
    let isActive: Bool
    var market: LondonStrategicEdgeMarket = .ukStocks
    /// The currency the pair says prices are quoted in (European shares).
    var quotedCurrency: String? = nil

    var id: String { "\(market.rawValue):\(pairID)" }
    var exchangeCode: String { market.exchangeCode }
    var countryCode: String { market.countryCode?.rawValue ?? "" }
    var currencyCode: String {
        if [.euStocks, .crypto].contains(market), let quotedCurrency { return quotedCurrency }
        // Some London lines trade in another currency (WETF is in dollars).
        // Sterling labels keep the pence default.
        if market == .ukStocks, let quotedCurrency, !Self.isSterling(quotedCurrency) {
            return quotedCurrency
        }
        return Self.currencyCode(forSymbol: symbol, market: market)
    }
    var assetType: AssetType {
        switch market {
        case .commodities: return .commodity
        case .crypto: return .crypto
        default: return .stock
        }
    }
    var providerInstrumentID: String { String(pairID) }

    /// Commodity symbols are pairs such as XAU/USD, priced in the quote currency.
    /// A three-letter code, or a known longer stablecoin code, from the pair’s
    /// stock details. Unit words such as "pence" are not currencies.
    static func quotedCurrency(unit: String?, currency: String?) -> String? {
        for candidate in [currency, unit] {
            let code = candidate?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
            let isCode = code.count == 3 || Self.stablecoinCodes.contains(code)
            if isCode, code.allSatisfy(\.isLetter) { return code }
        }
        return nil
    }

    private static let stablecoinCodes = ["USDT", "USDC", "FDUSD", "BUSD", "TUSD", "USDP"]

    static func isSterling(_ code: String) -> Bool {
        [CurrencyCode.gbp, CurrencyCode.gbx].contains(code.uppercased())
    }

    static func currencyCode(forSymbol symbol: String, market: LondonStrategicEdgeMarket) -> String {
        guard market == .commodities || market == .crypto else {
            return market.currencyCode
        }

        if let quote = symbol.split(separator: "/").dropFirst().first {
            let code = quote.uppercased()
            return (3...5).contains(code.count) ? code : market.currencyCode
        }

        guard market == .crypto else { return market.currencyCode }
        let uppercasedSymbol = symbol.uppercased()
        let knownCryptoQuotes = [
            "USDT", "USDC", "FDUSD", "BUSD", "TUSD", "USDP", "DAI",
            "USD", "EUR", "GBP", "BTC", "ETH", "BNB"
        ]
        return knownCryptoQuotes.first(where: { uppercasedSymbol.hasSuffix($0) }) ?? ""
    }
}

// MARK: - Provider

/// London Strategic Edge adapter for UK shares and daily candles.
/// London prices are quoted in pence and are represented internally as GBX.
struct LondonStrategicEdgeProvider: MarketDataProvider, MarketDataStockSplitProvider, MarketDataFullHistoryCorporateActionsProvider, MarketDataExchangeRateProvider, MarketIndexDataProvider, CompanyProfileProvider {
    let identifier = "london-strategic-edge"

    private let apiKey: String
    private let session: URLSession
    private static let historyBoundaryCache = RESTHistoryBoundaryCache()
    private let baseURL = "https://download.londonstrategicedge.com"

    init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    // MARK: Connection and search

    func testConnection() async throws -> String {
        let usage: UsageResponse = try await requestJSON(path: "/v3/usage", queryItems: [])

        let accessible = Set(usage.markets ?? [])
        let supportedMarkets = LondonStrategicEdgeMarket.allCases.filter { accessible.contains($0.rawValue) }
        guard !supportedMarkets.isEmpty else {
            throw LondonStrategicEdgeError.accessDenied(
                "The connected London Strategic Edge key does not include any market that Stockypoo supports."
            )
        }

        let plan = usage.plan ?? "current"
        let marketNames = supportedMarkets.map(\.displayName).joined(separator: ", ")
        return "Connected to London Strategic Edge. Available on the \(plan) plan: \(marketNames)."
    }

    /// MCP corporate actions have their own history and must not be clamped
    /// to the REST candle-history allowance at catalogue level.
    func referenceHistoryStartDate() async throws -> Date? {
        nil
    }

    /// REST reference datasets still obey the account's dated-history limit.
    /// Apply that limit per non-UK instrument so UK MCP history can go further back.
    private func restReferenceHistoryStartDate() async throws -> Date? {
        if let cached = await Self.historyBoundaryCache.value() {
            return cached
        }
        let usage: UsageResponse = try await requestJSON(path: "/v3/usage", queryItems: [])
        let first = usage.dataHistory?.first.flatMap {
            Self.utcDateFormatter.date(from: $0).map { Self.utcStartOfDay(for: $0) }
        }
        await Self.historyBoundaryCache.store(first)
        return first
    }

    func searchInstruments(
        matching query: String,
        market: LondonStrategicEdgeMarket = .ukStocks
    ) async throws -> [LondonStrategicEdgeInstrument] {
        let cleanedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedQuery.isEmpty else { return [] }

        let searchItems = [
            URLQueryItem(name: "market", value: market.rawValue),
            URLQueryItem(name: "q", value: cleanedQuery),
            URLQueryItem(name: "limit", value: "50")
        ]
        let response: PairSearchResponse = try await requestJSON(
            path: "/v3/pairs",
            queryItems: searchItems
        )

        let instruments = (response.pairs ?? []).compactMap { Self.instrument(from: $0, market: market) }
        guard instruments.isEmpty, !cleanedQuery.contains(where: { $0.isWhitespace }) else {
            return instruments
        }

        // The LSE catalogue supports exact-symbol lookup separately from its
        // general q search. Retry ticker-like queries through that route so
        // symbols containing punctuation, such as BP. and RR., are found.
        let exactResponse: PairSearchResponse = try await requestJSON(
            path: "/v3/pairs",
            queryItems: [
                URLQueryItem(name: "market", value: market.rawValue),
                URLQueryItem(name: "symbol", value: cleanedQuery),
                URLQueryItem(name: "limit", value: "50")
            ]
        )

        return (exactResponse.pairs ?? []).compactMap { Self.instrument(from: $0, market: market) }
    }

    // MARK: Market data

    func fetchDailyPrices(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataPricePoint] {
        guard startDate <= endDate else { return [] }

        let market = instrument.marketCode.flatMap(LondonStrategicEdgeMarket.init(rawValue:))
            ?? LondonStrategicEdgeMarket(exchangeCode: instrument.exchangeCode)
            ?? .ukStocks
        let selector = Int64(instrument.providerInstrumentID) != nil
            ? URLQueryItem(name: "pair_id", value: instrument.providerInstrumentID)
            : URLQueryItem(name: "symbol", value: instrument.symbol)

        let csv = try await requestDailyCSV(
            market: market.rawValue,
            selector: selector,
            from: Self.londonDateFormatter.string(from: startDate),
            to: Self.londonDateFormatter.string(from: endDate),
            // Keep historical quotes unadjusted. Split events adjust holding
            // quantities as of the valuation date; back-adjusted prices would
            // otherwise mismatch quantities when valuing dates before a split.
            additionalQueryItems: [
                URLQueryItem(name: "adjusted", value: "0")
            ] + (market == .crypto
                 ? [URLQueryItem(name: "quantity_units", value: "coin")]
                 : [])
        )

        let points = try Self.parsePriceCSV(
            csv,
            currencyCode: Self.priceCurrency(for: instrument, market: market),
            quantityUnits: market == .crypto ? "coin" : nil
        )
        guard !points.isEmpty else { throw LondonStrategicEdgeError.noPriceData }
        return points
    }

    /// Downloads daily index or commodity candles from the matching LSE market.
    /// Commodity quotes use the same daily observation model as index levels.
    func fetchDailyIndexPrices(
        symbol: String,
        currencyCode: String,
        market: MarketIndexProviderMarket,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketIndexPricePoint] {
        guard startDate <= endDate else { return [] }

        let csv = try await requestDailyCSV(
            market: market.rawValue,
            selector: URLQueryItem(name: "symbol", value: symbol),
            from: Self.utcDateFormatter.string(from: startDate),
            to: Self.utcDateFormatter.string(from: endDate)
        )

        let points = Self.parseIndexCSV(csv, currencyCode: currencyCode)
        guard !points.isEmpty else { throw LondonStrategicEdgeError.noPriceData }
        return points
    }

    /// Downloads daily GBP/USD candles and stores their reciprocal as USD/GBP.
    /// LSE publishes GBP_USD as USD per GBP; Stockypoo stores one USD in GBP.
    /// USD/GBP, as required by MarketDataExchangeRateProvider.
    func fetchDailyExchangeRates(from startDate: Date, through endDate: Date) async throws -> [MarketDataExchangeRatePoint] {
        try await fetchDailyExchangeRates(base: CurrencyCode.usd, quote: CurrencyCode.gbp, from: startDate, through: endDate)
    }

    /// Daily rates for any pair. Uses direct, inverse, or USD-cross rates.
    func fetchDailyExchangeRates(base: String, quote: String, from startDate: Date, through endDate: Date) async throws -> [MarketDataExchangeRatePoint] {
        guard startDate <= endDate else { return [] }
        if let direct = try await listedRates(base: base, quote: quote, from: startDate, through: endDate) { return direct }
        guard base != CurrencyCode.usd, quote != CurrencyCode.usd,
              let first = try await listedRates(base: base, quote: CurrencyCode.usd, from: startDate, through: endDate),
              let second = try await listedRates(base: CurrencyCode.usd, quote: quote, from: startDate, through: endDate)
        else { throw LondonStrategicEdgeError.noExchangeRateData }
        let secondByDay = Dictionary(second.map { ($0.rateDate, $0.rate) }, uniquingKeysWith: { $1 })
        let crossed = first.compactMap { point in
            secondByDay[point.rateDate].map {
                MarketDataExchangeRatePoint(rateDate: point.rateDate, baseCurrencyCode: base, quoteCurrencyCode: quote, rate: point.rate * $0)
            }
        }
        guard !crossed.isEmpty else { throw LondonStrategicEdgeError.noExchangeRateData }
        return crossed
    }

    private func listedRates(base: String, quote: String, from startDate: Date, through endDate: Date) async throws -> [MarketDataExchangeRatePoint]? {
        let firstDay = Self.utcStartOfDay(for: startDate)
        let lastDay = Self.utcStartOfDay(for: endDate)
        for inverted in [true, false] {
            let symbol = inverted ? "\(quote)_\(base)" : "\(base)_\(quote)"
            do {
                let csv = try await requestDailyCSV(
                    market: "forex", selector: URLQueryItem(name: "symbol", value: symbol),
                    from: Self.utcDateFormatter.string(from: startDate),
                    to: Self.utcDateFormatter.string(from: endDate)
                )
                let points = Self.parseForexCSV(csv, base: base, quote: quote, inverted: inverted)
                    .filter { $0.rateDate >= firstDay && $0.rateDate <= lastDay }
                if !points.isEmpty { return points }
            } catch LondonStrategicEdgeError.httpStatus(404, _) { continue }
        }
        return nil
    }

    func fetchDividendEvents(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataDividendEvent] {
        guard startDate <= endDate else { return [] }
        // Commodities pay no dividends. European share dividends are skipped
        // until the dividend dataset's symbols for them are confirmed.
        guard !Self.skipsCorporateActions(instrument) else { return [] }

        // The MCP corporate-actions catalogue provides the complete UK
        // dividend history, including payment and record dates. Keep the
        // existing REST path for non-UK listings.
        if ["LSE", "AIM"].contains(instrument.exchangeCode.uppercased()) {
            let actions = try await LondonStrategicEdgeMCPClient(apiKey: apiKey, session: session)
                .corporateActions(for: instrument, from: startDate, through: endDate)
            return actions.dividends
        }

        // REST datasets remain subject to the plan's dated-history boundary.
        let restStartDate = try await restReferenceHistoryStartDate().map {
            max(startDate, $0)
        } ?? startDate
        guard restStartDate <= endDate else { return [] }

        // Non-sterling listings (such as US shares) are not under GB. Ask
        // without a country and keep rows in the listing's own currency.
        let listingCurrency = MarketDataCurrencyCode.normalized(instrument.currencyCode)
        if ![CurrencyCode.gbp, CurrencyCode.gbx].contains(listingCurrency) {
            let rows = try await dividendRows(
                for: instrument, country: nil, from: restStartDate, through: endDate
            ) ?? []
            return rows.filter {
                MarketDataCurrencyCode.normalized($0.currencyCode) == listingCurrency
            }
        }

        if let events = try await dividendRows(
            for: instrument, country: "GB", from: restStartDate, through: endDate
        ) {
            return events
        }

        // Some London rows are not tagged with a country, so the GB query
        // misses them. Retry without it, keeping only sterling rows so a
        // same-named listing elsewhere cannot be imported.
        let untagged = try await dividendRows(
            for: instrument, country: nil, from: restStartDate, through: endDate
        ) ?? []
        return untagged.filter {
            [CurrencyCode.gbp, CurrencyCode.gbx].contains(MarketDataCurrencyCode.normalized($0.currencyCode))
        }
    }

    /// Returns nil when the provider has no stored rows for the selection.
    private func dividendRows(
        for instrument: MarketDataInstrument,
        country: String?,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataDividendEvent]? {
        do {
            let csv = try await requestReferenceCSV(
                dataset: "dividends",
                symbol: instrument.symbol,
                country: country,
                from: Self.utcDateFormatter.string(from: startDate),
                to: Self.utcDateFormatter.string(from: endDate)
            )
            return try Self.parseDividendCSV(csv, fallbackCurrencyCode: instrument.currencyCode)
        } catch LondonStrategicEdgeError.httpStatus(404, let message)
                    where message.contains("data-unavailable") {
            return nil
        }
    }

    static func skipsCorporateActions(_ instrument: MarketDataInstrument) -> Bool {
        [
            LondonStrategicEdgeMarket.commodities.rawValue,
            LondonStrategicEdgeMarket.euStocks.rawValue,
            LondonStrategicEdgeMarket.crypto.rawValue
        ].contains(instrument.marketCode)
    }

    /// Commodities are quoted in their pair's second currency. European shares
    /// keep the currency stored when they were added. Other markets use the
    /// market's own.
    static func priceCurrency(
        for instrument: MarketDataInstrument,
        market: LondonStrategicEdgeMarket
    ) -> String {
        switch market {
        case .ukStocks where !instrument.currencyCode.isEmpty
            && !LondonStrategicEdgeInstrument.isSterling(instrument.currencyCode):
            return instrument.currencyCode.uppercased()
        case .euStocks where !instrument.currencyCode.isEmpty:
            return instrument.currencyCode.uppercased()
        case .crypto where !instrument.currencyCode.isEmpty:
            return instrument.currencyCode.uppercased()
        default:
            return LondonStrategicEdgeInstrument.currencyCode(forSymbol: instrument.symbol, market: market)
        }
    }

    // MARK: Company profile

    func fetchCompanyProfile(
        symbol: String,
        countryCode: String,
        companyName: String,
        marketCode: String?
    ) async throws -> CompanyProfileClassification? {
        // The provider's direct symbol lookup is more reliable than q-search
        // for ETFs. For London listings, try the exchange-qualified symbol
        // first (VUSA.L), then the catalogue's original symbol.
        for candidate in Self.directProfileLookupSymbols(symbol: symbol, marketCode: marketCode) {
            guard let data = try await companyProfilePreview(catalogueSymbol: candidate) else { continue }
            if let profile = try Self.parseCompanyProfilePreview(data) { return profile }
        }

        guard let catalogueSymbol = try await profileCatalogueSymbol(
            symbol: symbol, countryCode: countryCode,
            companyName: companyName, marketCode: marketCode
        ), let data = try await companyProfilePreview(catalogueSymbol: catalogueSymbol) else { return nil }
        return try Self.parseCompanyProfilePreview(data)
    }

    /// Every column of the profile, for the catalogue detail screen.
    func fetchCompanyProfileDetails(
        symbol: String,
        countryCode: String,
        companyName: String,
        marketCode: String?
    ) async throws -> CompanyProfileDetails? {
        for candidate in Self.directProfileLookupSymbols(symbol: symbol, marketCode: marketCode) {
            guard let data = try await companyProfilePreview(catalogueSymbol: candidate) else { continue }
            if let details = try CompanyProfileDetails.parse(data) { return details }
        }

        guard let catalogueSymbol = try await profileCatalogueSymbol(
            symbol: symbol, countryCode: countryCode,
            companyName: companyName, marketCode: marketCode
        ), let data = try await companyProfilePreview(catalogueSymbol: catalogueSymbol) else { return nil }
        return try CompanyProfileDetails.parse(data)
    }

    /// Symbols that safely name a listing without a catalogue search. A bare
    /// ticker is only unambiguous for US shares: European and Canadian ones
    /// collide with other companies (MC is also Moelis).
    static func directProfileLookupSymbols(symbol: String, marketCode: String?) -> [String] {
        let cleaned = symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleaned.isEmpty else { return [] }

        switch marketCode.flatMap(LondonStrategicEdgeMarket.init(rawValue:)) {
        case .ukStocks:
            if cleaned.hasSuffix(".L") { return [cleaned] }
            // BP. is listed in the profiles as BP.L, not BP..L.
            return [cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ".")) + ".L"]
        case .usStocks:
            return [cleaned]
        default:
            return []
        }
    }

    private func profileCatalogueSymbol(
        symbol: String,
        countryCode: String,
        companyName: String,
        marketCode: String?
    ) async throws -> String? {
        // Profile symbols don't follow the price symbols (Lloyds is LLOY.L,
        // Shell is also SHEL), so take the symbol from the dataset's catalogue.
        // Two words narrow common names; one word is the fallback.
        let words = Self.searchWords(companyName)
        var queries = [words.prefix(2).joined(separator: " "), words.first ?? ""]
        if words.isEmpty { queries = [] }
        if words.count < 2 { queries = Array(queries.prefix(1)) }
        // Some provider catalogues index a company under its legal or brand
        // name rather than the name stored in Stockypoo. Always try the
        // listing ticker as a final lookup key as well.
        if !symbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            queries.append(symbol)
        }
        var seenQueries = Set<String>()
        queries = queries.filter { !$0.isEmpty && seenQueries.insert($0).inserted }

        for query in queries {
            let catalogue: CompanyProfileCatalogue = try await requestJSON(
                path: "/v3/reference",
                queryItems: [
                    URLQueryItem(name: "dataset", value: "company_profiles"),
                    URLQueryItem(name: "q", value: query)
                ]
            )
            if let profileSymbol = Self.profileSymbol(
                in: catalogue.series,
                symbol: symbol,
                countryCode: countryCode,
                companyName: companyName,
                marketCode: marketCode
            ) {
                return profileSymbol
            }
        }
        return nil
    }

    private func companyProfilePreview(catalogueSymbol: String) async throws -> Data? {
        // /v3/reference only lists which profiles exist. The profile itself
        // comes from /v3/reference/preview, whose rows hold sector and industry.
        do {
            return try await requestData(
                path: "/v3/reference/preview",
                queryItems: [
                    URLQueryItem(name: "dataset", value: "company_profiles"),
                    URLQueryItem(name: "symbol", value: catalogueSymbol)
                ]
            )
        } catch LondonStrategicEdgeError.httpStatus(404, let message)
                    where message.contains("data-unavailable") {
            return nil
        }
    }

    /// Splits from the catalogue entry with this pair ID.
    private func pairSplits(
        for instrument: MarketDataInstrument,
        pairID: Int64,
        market: LondonStrategicEdgeMarket,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataStockSplitEvent] {
        var data = try await requestData(
            path: "/v3/pairs",
            queryItems: [
                URLQueryItem(name: "market", value: market.rawValue),
                URLQueryItem(name: "q", value: instrument.symbol),
                URLQueryItem(name: "limit", value: "50")
            ]
        )
        var events = try Self.stockSplits(fromPairsJSON: data, pairID: pairID)
        if events == nil {
            // Tickers with punctuation only resolve through the exact route.
            data = try await requestData(
                path: "/v3/pairs",
                queryItems: [
                    URLQueryItem(name: "market", value: market.rawValue),
                    URLQueryItem(name: "symbol", value: instrument.symbol),
                    URLQueryItem(name: "limit", value: "50")
                ]
            )
            events = try Self.stockSplits(fromPairsJSON: data, pairID: pairID)
        }
        let first = Self.utcStartOfDay(for: startDate)
        let last = Self.utcStartOfDay(for: endDate)
        return (events ?? []).filter { $0.effectiveDate >= first && $0.effectiveDate <= last }
    }

    /// Reads one pair's `splits` array from a /v3/pairs response, or nil when
    /// that pair is not in the response. The volume factor is the share-count
    /// multiplier: 2.0 is a 2-for-1 split and 0.1 is a 1-for-10 consolidation.
    static func stockSplits(
        fromPairsJSON data: Data,
        pairID: Int64
    ) throws -> [MarketDataStockSplitEvent]? {
        let response: PairSearchResponse
        do {
            response = try JSONDecoder().decode(PairSearchResponse.self, from: data)
        } catch {
            throw LondonStrategicEdgeError.invalidResponse
        }
        guard let pair = response.pairs?.first(where: { $0.pairID == pairID }) else { return nil }

        return (pair.splits ?? []).compactMap { row -> MarketDataStockSplitEvent? in
            guard let dateText = row.date,
                  let date = utcDateFormatter.date(from: dateText) else { return nil }
            let volume = row.volumeFactor ?? row.priceFactor.map { 1 / $0 }
            guard let volume, volume > 0, volume != 1,
                  let (newShares, oldShares) = exactShareRatio(volume) else { return nil }
            return MarketDataStockSplitEvent(
                effectiveDate: utcStartOfDay(for: date),
                numerator: newShares,
                denominator: oldShares,
                actionTypeRawValue: row.type
            )
        }.sorted { $0.effectiveDate < $1.effectiveDate }
    }

    /// A small integer ratio where one exists, otherwise the provider factor
    /// per one old share. Bonus issues often have no simple ratio.
    private static func exactShareRatio(_ value: Double) -> (Decimal, Decimal)? {
        if let (newShares, oldShares) = shareRatio(value) {
            return (Decimal(newShares), Decimal(oldShares))
        }
        guard value.isFinite,
              let factor = Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX")) else {
            return nil
        }
        return (factor, Decimal(1))
    }

    /// Converts a share-count multiplier to a small integer ratio without
    /// introducing binary floating-point artefacts.
    private static func shareRatio(_ value: Double) -> (Int, Int)? {
        for oldShares in 1...100 {
            let scaled = value * Double(oldShares)
            let newShares = scaled.rounded()
            if newShares >= 1, abs(scaled - newShares) < 1e-6 {
                return (Int(newShares), oldShares)
            }
        }
        return nil
    }

    func fetchStockSplits(
        for instrument: MarketDataInstrument,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketDataStockSplitEvent] {
        guard startDate <= endDate else { return [] }
        // Commodities and crypto have no stock splits.
        guard ![
            LondonStrategicEdgeMarket.commodities.rawValue,
            LondonStrategicEdgeMarket.crypto.rawValue
        ].contains(instrument.marketCode) else { return [] }

        if ["LSE", "AIM"].contains(instrument.exchangeCode.uppercased()) {
            let actions = try await LondonStrategicEdgeMCPClient(apiKey: apiKey, session: session)
                .corporateActions(for: instrument, from: startDate, through: endDate)
            return actions.splits
        }

        // The pair catalogue lists each listing's splits by pair ID, keeping
        // same-ticker listings in different markets separate.
        if let pairID = Int64(instrument.providerInstrumentID),
           let market = instrument.marketCode.flatMap(LondonStrategicEdgeMarket.init(rawValue:)) {
            return try await pairSplits(
                for: instrument, pairID: pairID, market: market,
                from: startDate, through: endDate
            )
        }
        // A European share without a pair ID has no safe symbol-only lookup.
        guard instrument.marketCode != LondonStrategicEdgeMarket.euStocks.rawValue else { return [] }

        let restStartDate = try await restReferenceHistoryStartDate().map {
            max(startDate, $0)
        } ?? startDate
        guard restStartDate <= endDate else { return [] }

        // US and other non-sterling listings are not found under GB. London
        // stocks keep the filter: split rows carry no currency to tell
        // same-named listings apart.
        let isSterling = [CurrencyCode.gbp, CurrencyCode.gbx].contains(
            MarketDataCurrencyCode.normalized(instrument.currencyCode)
        )

        do {
            let csv = try await requestReferenceCSV(
                dataset: "stock_splits",
                symbol: instrument.symbol,
                country: isSterling ? "GB" : nil,
                from: Self.utcDateFormatter.string(from: restStartDate),
                to: Self.utcDateFormatter.string(from: endDate)
            )
            return try Self.parseStockSplitCSV(csv)
        } catch LondonStrategicEdgeError.httpStatus(404, let message)
                    where message.contains("data-unavailable") {
            // No stored split rows is normal for a company with no split
            // during the selected period; it is not a provider sync failure.
            return []
        }
    }
}

// MARK: - Networking

private extension LondonStrategicEdgeProvider {
    func requestJSON<Response: Decodable>(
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

    /// Downloads one reference-data collection as CSV.
    /// Dates are inclusive and are applied to the collection's effective_date.
    func requestReferenceCSV(
        dataset: String,
        symbol: String,
        country: String?,
        from startDay: String?,
        to endDay: String?
    ) async throws -> String {
        var queryItems = [
            URLQueryItem(name: "dataset", value: dataset),
            URLQueryItem(name: "symbol", value: symbol),
            URLQueryItem(name: "format", value: "csv")
        ]
        if let startDay {
            queryItems.append(URLQueryItem(name: "from", value: startDay))
        }
        if let endDay {
            queryItems.append(URLQueryItem(name: "to", value: endDay))
        }
        if let country {
            queryItems.append(URLQueryItem(name: "country", value: country))
        }
        let data = try await requestData(path: "/v3/reference/export", queryItems: queryItems)
        guard let csv = String(data: data, encoding: .utf8) else {
            throw LondonStrategicEdgeError.invalidResponse
        }
        return csv
    }

    /// Requests a daily-candle CSV export.
    /// `selector` picks the instrument, by either `pair_id` or `symbol`.
    func requestDailyCSV(
        market: String,
        selector: URLQueryItem,
        from startDay: String,
        to endDay: String,
        additionalQueryItems: [URLQueryItem] = []
    ) async throws -> String {
        let queryItems = [
            URLQueryItem(name: "market", value: market),
            selector,
            URLQueryItem(name: "timeframe", value: "1d"),
            URLQueryItem(name: "from", value: startDay),
            URLQueryItem(name: "to", value: endDay),
            URLQueryItem(name: "format", value: "csv")
        ] + additionalQueryItems

        let data = try await requestData(path: "/v3/export", queryItems: queryItems)

        guard let csv = String(data: data, encoding: .utf8) else {
            throw LondonStrategicEdgeError.invalidResponse
        }
        return csv
    }

    func requestData(path: String, queryItems: [URLQueryItem]) async throws -> Data {
        let request = try makeRequest(path: path, queryItems: queryItems)

        try await ProviderRequestGate.shared.waitTurn(for: requestQuotaIdentifier)
        let (data, response) = try await session.data(for: request)

        try await validate(response, data: data)
        return data
    }

    func makeRequest(path: String, queryItems: [URLQueryItem]) throws -> URLRequest {
        guard !apiKey.isEmpty else { throw LondonStrategicEdgeError.invalidAPIKey }

        var components = URLComponents(string: baseURL + path)
        components?.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components?.url else { throw LondonStrategicEdgeError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.setValue("application/json, text/csv", forHTTPHeaderField: "Accept")
        return request
    }

    func validate(_ response: URLResponse, data: Data) async throws {
        guard let http = response as? HTTPURLResponse else {
            throw LondonStrategicEdgeError.invalidResponse
        }

        switch http.statusCode {
        case 200..<300:
            return

        case 401:
            throw LondonStrategicEdgeError.invalidAPIKey

        case 429:
            let error = MarketDataProviderError.rateLimited(
                message: LondonStrategicEdgeError.rateLimitExceeded.localizedDescription,
                retryAfter: MarketDataProviderError.retryDate(from: http)
            )
            await ProviderRequestGate.shared.record(error, for: requestQuotaIdentifier)
            throw error

        default:
            let message = String(data: data, encoding: .utf8) ?? "Request failed."
            throw LondonStrategicEdgeError.httpStatus(http.statusCode, message)
        }
    }
}

// MARK: - Parsing

extension LondonStrategicEdgeProvider {
    /// Parses daily index exports. LSE's index export uses UTC candle
    /// timestamps and may omit the separate date column.
    static func parseIndexCSV(
        _ text: String,
        currencyCode: String
    ) -> [MarketIndexPricePoint] {
        guard let table = CSVTable(text) else { return [] }

        let points = table.rows.compactMap { row -> MarketIndexPricePoint? in
            guard let close = table.decimal("close", in: row), close > .zero else {
                return nil
            }

            let explicitDate = table.date("date", in: row, using: utcDateFormatter)
            let timestampDate = table.date("time", in: row, using: utcTimestampFormatter)
            guard let date = explicitDate ?? timestampDate else { return nil }

            return MarketIndexPricePoint(
                tradingDate: utcStartOfDay(for: date),
                indexValue: close,
                currencyCode: MarketDataCurrencyCode.normalized(currencyCode)
            )
        }

        return points.sorted { $0.tradingDate < $1.tradingDate }
    }

    /// LSE's daily Forex export timestamps each candle at the start of its
    /// New York trading day (the UTC evening before the session date). When
    /// the CSV has no explicit date column, the session date is the next UTC day.
    static func parseForexCSV(_ text: String, base: String = CurrencyCode.usd, quote: String = CurrencyCode.gbp, inverted: Bool = true) -> [MarketDataExchangeRatePoint] {
        guard let table = CSVTable(text) else { return [] }

        let points = table.rows.compactMap { row -> MarketDataExchangeRatePoint? in
            guard let close = table.decimal("close", in: row), close > .zero else {
                return nil
            }

            let explicitDate = table.date("date", in: row, using: utcDateFormatter)
            let timestamp = table.date("time", in: row, using: utcTimestampFormatter)
            let sessionDate = timestamp.flatMap {
                utcCalendar.date(byAdding: .day, value: 1, to: $0)
            }
            guard let rateDate = explicitDate ?? sessionDate else { return nil }

            return MarketDataExchangeRatePoint(
                rateDate: utcStartOfDay(for: rateDate),
                baseCurrencyCode: base,
                quoteCurrencyCode: quote,
                rate: inverted ? Decimal(1) / close : close
            )
        }

        return points.sorted { $0.rateDate < $1.rateDate }
    }

    /// Parses LSE dividend reference rows. UK ordinary-share dividends are
    /// quoted in pence (GBX); the response currency is retained when supplied.
    static func parseDividendCSV(
        _ text: String,
        fallbackCurrencyCode: String = CurrencyCode.gbx
    ) throws -> [MarketDataDividendEvent] {
        guard let table = CSVTable(text) else { return [] }
        guard table.hasColumns(["effective_date", "dividend_amount"]) else {
            throw LondonStrategicEdgeError.invalidResponse
        }

        return try table.rows.compactMap { row in
            guard let dateText = table.value("effective_date", in: row),
                  let exDate = utcDateFormatter.date(from: dateText) else {
                throw LondonStrategicEdgeError.invalidResponse
            }
            guard let amount = table.decimal("dividend_amount", in: row), amount > .zero else {
                // Null and zero-value rows are not payable cash dividends.
                return nil
            }

            let rawCurrency = table.value("currency", in: row)
                .flatMap { $0 == "\\N" || $0.isEmpty ? nil : $0 }
                ?? fallbackCurrencyCode
            let rawType = table.value("dividend_type", in: row)
                .flatMap { $0 == "\\N" || $0.isEmpty ? nil : $0 }
                ?? "cash"
            let normalizedType: String
            switch rawType.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
            case "CD", "CASH", "CASH DIVIDEND", "REGULAR", "INTERIM", "FINAL":
                normalizedType = "cash"
            default:
                normalizedType = rawType
            }

            return MarketDataDividendEvent(
                exDate: utcStartOfDay(for: exDate),
                amountPerShare: amount,
                currencyCode: MarketDataCurrencyCode.normalized(rawCurrency),
                paymentDate: table.date("payment_date", in: row, using: utcDateFormatter).map { utcStartOfDay(for: $0) },
                recordDate: table.date("record_date", in: row, using: utcDateFormatter).map(utcStartOfDay(for:)),
                eventTypeRawValue: normalizedType
            )
        }.sorted { $0.exDate < $1.exDate }
    }

    /// Exchange suffixes in the profile catalogue. .PA and .AS appear in
    /// LSE's data; the others follow the same convention but are unconfirmed.
    private static let europeanSuffixes = [
        ".PA", ".AS", ".DE", ".MI", ".MC", ".BR", ".HE", ".ST", ".OL", ".CO", ".LS", ".VI", ".IR", ".SW"
    ]

    /// Picks this listing's symbol from catalogue search results. The country
    /// and company name must match, so an ADR or leveraged ETP isn't chosen.
    static func profileSymbol(
        in series: [CompanyProfileSeries],
        symbol: String,
        countryCode: String,
        companyName: String,
        marketCode: String? = nil
    ) -> String? {
        func base(_ value: String) -> String {
            // Only known exchange suffixes are dropped, so share classes
            // such as BRK.B stay distinct.
            var text = value.uppercased()
            for suffix in [".TO", ".NE", ".CN", ".L", ".V"] + europeanSuffixes where text.hasSuffix(suffix) {
                text.removeLast(suffix.count)
                break
            }
            return text.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }

        let country = countryCode.uppercased() == "UK" ? "GB" : countryCode.uppercased()
        let firstWord = nameWords(companyName).first
        let countryMatches: (CompanyProfileSeries) -> Bool = {
            country.isEmpty || $0.country?.uppercased() == country
        }
        // UK-domicile and UK-listing are different concepts for ETFs.
        // Prefer the London-listed profile when the catalogue contains the
        // same base ticker and issuer name, even if the fund is domiciled
        // elsewhere (for example VUSA.L is domiciled in Ireland).
        if marketCode == LondonStrategicEdgeMarket.ukStocks.rawValue {
            if let londonListing = series.first(where: {
                $0.symbol.uppercased().hasSuffix(".L")
                    && base($0.symbol) == base(symbol)
                    && (firstWord == nil || nameWords($0.name ?? "").first == firstWord)
            }) {
                return londonListing.symbol
            }
        }

        let candidates = series.filter {
            countryMatches($0)
                && (firstWord == nil || nameWords($0.name ?? "").first == firstWord)
        }
        // A bare European ticker also names US and Canadian listings (MC,
        // OR, ASML), so prefer the entry with a European exchange suffix.
        if marketCode == LondonStrategicEdgeMarket.euStocks.rawValue {
            if let european = candidates.first(where: {
                let upper = $0.symbol.uppercased()
                return europeanSuffixes.contains { upper.hasSuffix($0) } && base($0.symbol) == base(symbol)
            }) {
                return european.symbol
            }

            // Legal-name differences can defeat the name filter even when
            // the provider has the exact European listing. A matching base
            // ticker plus a recognised European suffix and country (when
            // supplied) is a sufficiently specific fallback.
            if let european = series.first(where: {
                let upper = $0.symbol.uppercased()
                return countryMatches($0)
                    && europeanSuffixes.contains { upper.hasSuffix($0) }
                    && base($0.symbol) == base(symbol)
            }) {
                return european.symbol
            }
        }
        let exact = candidates.first { $0.symbol.uppercased() == symbol.uppercased() }
        return (exact ?? candidates.first { base($0.symbol) == base(symbol) })?.symbol
    }

    /// Words used to compare names. Accents are folded (Moët is moet).
    private static func nameWords(_ name: String) -> [String] {
        words(in: name, foldingAccents: true)
    }

    /// Words used to search the catalogue. Search is accent-sensitive, so
    /// accents stay (searching "Oreal" finds Borealis, not L'Oréal).
    static func searchWords(_ name: String) -> [String] {
        words(in: name, foldingAccents: false)
    }

    /// A lone letter from an apostrophe (L'Oréal) is dropped when other
    /// words remain.
    private static func words(in name: String, foldingAccents: Bool) -> [String] {
        let text = foldingAccents
            ? name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            : name
        let words = text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0 != "the" }
        let longer = words.filter { $0.count > 1 }
        return longer.isEmpty ? words : longer
    }

    /// Parses a /v3/reference/preview company profile response.
    static func parseCompanyProfilePreview(_ data: Data) throws -> CompanyProfileClassification? {
        struct Preview: Decodable {
            struct Row: Decodable {
                let sector: String?
                let industry: String?
                let beta: Double?
                let country: String?
                let updatedAt: String?
                let isETF: BooleanFlag?
                let isFund: BooleanFlag?

                enum CodingKeys: String, CodingKey {
                    case sector, industry, beta, country
                    case updatedAt = "updated_at"
                    case isETF = "is_etf"
                    case isFund = "is_fund"
                }
            }

            /// LSE currently sends these flags as 0/1 numbers. Accept booleans
            /// and numeric strings as well so a provider format change is harmless.
            struct BooleanFlag: Decodable {
                let value: Bool

                init(from decoder: Decoder) throws {
                    let container = try decoder.singleValueContainer()
                    if let value = try? container.decode(Bool.self) {
                        self.value = value
                    } else if let value = try? container.decode(Int.self) {
                        self.value = value != 0
                    } else if let value = try? container.decode(String.self) {
                        self.value = value == "1" || value.lowercased() == "true"
                    } else {
                        throw DecodingError.typeMismatch(
                            Bool.self,
                            DecodingError.Context(
                                codingPath: decoder.codingPath,
                                debugDescription: "Expected a boolean or 0/1 flag."
                            )
                        )
                    }
                }
            }
            let rows: [Row]
        }

        let preview: Preview
        do {
            preview = try JSONDecoder().decode(Preview.self, from: data)
        } catch {
            throw LondonStrategicEdgeError.invalidResponse
        }
        guard let row = preview.rows.first else { return nil }

        return CompanyProfileClassification(
            sector: StockClassification.cleaned(row.sector),
            industry: StockClassification.cleaned(row.industry),
            beta: row.beta,
            providerUpdatedAt: row.updatedAt.flatMap { utcTimestampFormatter.date(from: $0) },
            countryCode: StockClassification.cleaned(row.country)?.uppercased(),
            assetType: {
                if row.isETF?.value == true { return .etf }
                if row.isFund?.value == true { return .fund }
                if row.isETF != nil || row.isFund != nil { return .stock }
                return nil
            }()
        )
    }

    /// Parses LSE split rows. split_from and split_to describe old and new
    /// shares respectively, so a 1-for-5 split becomes a 5:1 Stockypoo ratio.
    static func parseStockSplitCSV(_ text: String) throws -> [MarketDataStockSplitEvent] {
        guard let table = CSVTable(text) else { return [] }
        guard table.hasColumns(["effective_date", "split_from", "split_to"]) else {
            throw LondonStrategicEdgeError.invalidResponse
        }

        return try table.rows.compactMap { row in
            guard let dateText = table.value("effective_date", in: row),
                  let effectiveDate = utcDateFormatter.date(from: dateText),
                  let oldShares = table.decimal("split_from", in: row),
                  let newShares = table.decimal("split_to", in: row),
                  oldShares > .zero,
                  newShares > .zero else {
                throw LondonStrategicEdgeError.invalidResponse
            }

            return MarketDataStockSplitEvent(
                effectiveDate: utcStartOfDay(for: effectiveDate),
                numerator: newShares,
                denominator: oldShares,
                actionTypeRawValue: table.value("type", in: row)
            )
        }.sorted { $0.effectiveDate < $1.effectiveDate }
    }

    /// Splits CSV text into rows of fields, honouring quoted fields.
    static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        let characters = Array(text)
        var index = 0

        while index < characters.count {
            let character = characters[index]

            if character == "\"" {
                let isEscapedQuote = quoted
                    && index + 1 < characters.count
                    && characters[index + 1] == "\""

                if isEscapedQuote {
                    field.append("\"")
                    index += 1
                } else {
                    quoted.toggle()
                }
            } else if character == ",", !quoted {
                row.append(field)
                field = ""
            } else if character == "\n" || character == "\r" || character == "\r\n", !quoted {
                // Swift reads CR+LF as a single Character, so no look-ahead is needed.
                row.append(field)
                if row.contains(where: { !$0.isEmpty }) {
                    rows.append(row)
                }
                row = []
                field = ""
            } else {
                field.append(character)
            }

            index += 1
        }

        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }

    /// Parses a daily share-price export into price points, oldest first.
    static func parsePriceCSV(
        _ text: String,
        currencyCode: String = CurrencyCode.gbx,
        quantityUnits: String? = nil
    ) throws -> [MarketDataPricePoint] {
        guard let table = CSVTable(text) else {
            throw LondonStrategicEdgeError.noPriceData
        }
        guard table.hasColumns(["open", "high", "low", "close"]),
              table.hasColumns(["date"]) || table.hasColumns(["time"]) else {
            throw LondonStrategicEdgeError.invalidResponse
        }

        let points = table.rows.compactMap { row -> MarketDataPricePoint? in
            let explicitDate = table.date("date", in: row, using: utcDateFormatter)
            let timestamp = table.date("time", in: row, using: utcTimestampFormatter)
            guard
                let date = explicitDate ?? timestamp.map({ londonSessionDate(from: $0) }),
                let open = table.decimal("open", in: row),
                let high = table.decimal("high", in: row),
                let low = table.decimal("low", in: row),
                let close = table.decimal("close", in: row)
            else { return nil }

            let rawVolume = table.value("volume", in: row)
            let volume = rawVolume.flatMap { Int64($0) } ?? 0
            let volumeCoin: Decimal? = quantityUnits == "coin"
                ? (table.decimal("volume_coin", in: row) ?? table.decimal("volume", in: row))
                : nil

            return MarketDataPricePoint(
                tradingDate: date,
                openPrice: open,
                highPrice: high,
                lowPrice: low,
                closePrice: close,
                adjustedClosePrice: nil,
                volume: volume,
                volumeCoin: volumeCoin,
                currencyCode: currencyCode
            )
        }

        return points.sorted { $0.tradingDate < $1.tradingDate }
    }

    /// USDT is converted at the US dollar rate.
    private static let supportedCryptoQuotes = [CurrencyCode.usdt, CurrencyCode.usd]

    private static func instrument(
        from pair: Pair,
        market: LondonStrategicEdgeMarket
    ) -> LondonStrategicEdgeInstrument? {
        guard
            let symbol = pair.symbol?.trimmingCharacters(in: .whitespacesAndNewlines),
            !symbol.isEmpty,
            let name = pair.name?.trimmingCharacters(in: .whitespacesAndNewlines),
            !name.isEmpty,
            let pairID = pair.pairID
        else { return nil }

        let instrument = LondonStrategicEdgeInstrument(
            symbol: symbol,
            name: name,
            pairID: pairID,
            isActive: pair.active ?? true,
            market: market,
            quotedCurrency: LondonStrategicEdgeInstrument.quotedCurrency(
                unit: pair.stockDetails?.priceUnit,
                currency: pair.stockDetails?.currency
            )
        )
        // Only offer crypto pairs that can be converted to pounds. A BTC or ETH
        // quote would need a second price, which Stockypoo does not fetch.
        if market == .crypto, !supportedCryptoQuotes.contains(instrument.currencyCode) {
            return nil
        }
        return instrument
    }
}

// MARK: - Dates

private extension LondonStrategicEdgeProvider {
    static let utcTimeZone = TimeZone(secondsFromGMT: 0)!

    static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utcTimeZone
        return calendar
    }()

    static let londonDateFormatter = makeFormatter(
        format: "yyyy-MM-dd",
        timeZone: TimeZone(identifier: "Europe/London")!
    )

    static let utcDateFormatter = makeFormatter(
        format: "yyyy-MM-dd",
        timeZone: utcTimeZone
    )

    static let utcTimestampFormatter = makeFormatter(
        format: "yyyy-MM-dd HH:mm:ss",
        timeZone: utcTimeZone
    )

    static let londonTimeZone = TimeZone(identifier: "Europe/London")!

    static let londonCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = londonTimeZone
        return calendar
    }()

    /// LSE's time is a UTC instant; UK share session dates use the London calendar.
    /// The returned date is normalized to midnight UTC for persistence.
    static func londonSessionDate(from utcTimestamp: Date) -> Date {
        let components = londonCalendar.dateComponents([.year, .month, .day], from: utcTimestamp)
        return utcCalendar.date(from: components)!
    }

    static func makeFormatter(format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    static func utcStartOfDay(for date: Date) -> Date {
        utcCalendar.startOfDay(for: date)
    }
}

// MARK: - Response models

extension LondonStrategicEdgeProvider {
    struct UsageResponse: Decodable {
        let plan: String?
        let markets: [String]?
        let dataHistory: DataHistory?

        enum CodingKeys: String, CodingKey {
            case plan
            case markets
            case dataHistory = "data_history"
        }
    }

    struct DataHistory: Decodable {
        let first: String?
    }

    struct PairSearchResponse: Decodable {
        let pairs: [Pair]?
    }

    struct Pair: Decodable {
        let active: Bool?
        let name: String?
        let pairID: Int64?
        let symbol: String?
        let stockDetails: StockDetails?
        let splits: [SplitRow]?

        struct SplitRow: Decodable {
            let date: String?
            let type: String?
            let priceFactor: Double?
            let volumeFactor: Double?

            enum CodingKeys: String, CodingKey {
                case date
                case type
                case priceFactor = "price_factor"
                case volumeFactor = "volume_factor"
            }
        }

        struct StockDetails: Decodable {
            let currency: String?
            let priceUnit: String?

            enum CodingKeys: String, CodingKey {
                case currency
                case priceUnit = "price_unit"
            }
        }

        enum CodingKeys: String, CodingKey {
            case active
            case name
            case pairID = "pair_id"
            case symbol
            case stockDetails = "stock_details"
            case splits
        }
    }
}

// MARK: - CSV table

/// A parsed CSV export whose cells are looked up by column name.
private struct CSVTable {
    let rows: [[String]]
    private let columns: [String: Int]

    /// Returns nil when the text has no header row.
    init?(_ text: String) {
        let allRows = LondonStrategicEdgeProvider.parseCSV(text)
        guard let header = allRows.first else { return nil }

        let namedColumns = header.enumerated().map { index, title in
            let name = title
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\"", with: "")
                .lowercased()
            return (name, index)
        }

        // A repeated column name keeps its first position instead of crashing.
        columns = Dictionary(namedColumns, uniquingKeysWith: { first, _ in first })
        rows = Array(allRows.dropFirst())
    }

    func hasColumns(_ names: [String]) -> Bool {
        names.allSatisfy { columns[$0] != nil }
    }

    func value(_ column: String, in row: [String]) -> String? {
        guard let index = columns[column], row.indices.contains(index) else {
            return nil
        }
        return row[index]
    }

    func decimal(_ column: String, in row: [String]) -> Decimal? {
        value(column, in: row).flatMap {
            Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX"))
        }
    }

    func date(_ column: String, in row: [String], using formatter: DateFormatter) -> Date? {
        value(column, in: row).flatMap { formatter.date(from: $0) }
    }
}
