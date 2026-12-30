import Foundation
import CoreData

// MARK: - Managed objects

// Properties are supplied by Core Data's Category/Extension code generation.
@objc(MarketIndex)
public class MarketIndex: NSManagedObject {
}

@objc(IndexPriceBar)
public class IndexPriceBar: NSManagedObject {
}

@objc(PortfolioBenchmark)
public class PortfolioBenchmark: NSManagedObject {
}

// MARK: - Return type

enum MarketIndexProviderMarket: String {
    case indices
    case commodities
}

enum IndexReturnType: String, CaseIterable {
    case price
    case totalReturn

    var title: String {
        switch self {
        case .price: return "Price Return"
        case .totalReturn: return "Total Return"
        }
    }
}

// MARK: - MarketIndex

extension MarketIndex {
    convenience init(
        context: NSManagedObjectContext,
        name: String,
        symbol: String,
        market: String,
        countryCode: String,
        currencyCode: String,
        providerSymbol: String,
        providerReturnType: IndexReturnType = .price
    ) {
        self.init(context: context)
        self.id = UUID()
        self.name = name
        self.symbol = symbol
        self.market = market
        self.countryCode = countryCode
        self.currencyCode = currencyCode
        self.providerSymbol = providerSymbol
        self.providerReturnTypeRawValue = providerReturnType.rawValue
        self.isActive = true
    }

    var providerReturnType: IndexReturnType {
        get {
            guard let rawValue = providerReturnTypeRawValue,
                  let returnType = IndexReturnType(rawValue: rawValue) else {
                return .price
            }
            return returnType
        }
        set {
            providerReturnTypeRawValue = newValue.rawValue
        }
    }
}

// MARK: - IndexPriceBar

extension IndexPriceBar {
    convenience init(
        context: NSManagedObjectContext,
        marketIndex: MarketIndex,
        tradingDate: Date,
        indexValue: Decimal,
        returnType: IndexReturnType,
        sourceIdentifier: String,
        fetchedAt: Date = Date()
    ) {
        self.init(context: context)
        self.id = UUID()
        self.marketIndex = marketIndex
        self.tradingDate = UTCDateBoundary.startOfDay(for: tradingDate)
        self.indexValue = NSDecimalNumber(decimal: indexValue)
        self.returnTypeRawValue = returnType.rawValue
        self.sourceIdentifier = sourceIdentifier
        self.fetchedAt = fetchedAt
    }

    var returnType: IndexReturnType? {
        guard let returnTypeRawValue else { return nil }
        return IndexReturnType(rawValue: returnTypeRawValue)
    }
}

// MARK: - PortfolioBenchmark

extension PortfolioBenchmark {
    convenience init(
        context: NSManagedObjectContext,
        portfolio: Portfolio,
        marketIndex: MarketIndex
    ) {
        self.init(context: context)
        self.id = UUID()
        self.addedAt = Date()
        self.portfolio = portfolio
        self.marketIndex = marketIndex
    }
}

// MARK: - Catalogue seeding

/// Initial reference catalogue. Provider symbols are deliberately kept
/// separate from display symbols so provider-specific mappings can change.
enum MarketIndexCatalogueSeeder {
    private struct Definition {
        let name: String
        let symbol: String
        let market: String
        let countryCode: String
        let currencyCode: String
        let providerSymbol: String
        let providerReturnType: IndexReturnType
        let providerMarket: MarketIndexProviderMarket = .indices
    }

    private static let definitions: [Definition] = [
        Definition(
            name: "FTSE 100",
            symbol: "UKX",
            market: "London",
            countryCode: "GB",
            currencyCode: CurrencyCode.gbp,
            providerSymbol: "BUK100N",
            providerReturnType: .totalReturn
        ),
        Definition(
            name: "S&P 500",
            symbol: "SPX",
            market: "United States",
            countryCode: "US",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "SPX",
            providerReturnType: .price
        ),
        Definition(
            name: "NASDAQ Composite",
            symbol: "IXIC",
            market: "United States",
            countryCode: "US",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "XCMP",
            providerReturnType: .totalReturn
        ),
        Definition(
            name: "FTSE 250",
            symbol: "MCX",
            market: "London",
            countryCode: "GB",
            currencyCode: CurrencyCode.gbp,
            providerSymbol: "BUK250N",
            providerReturnType: .totalReturn
        ),
        Definition(
            name: "Germany 40 (DAX)",
            symbol: "DAX",
            market: "Germany",
            countryCode: "DE",
            currencyCode: "EUR",
            providerSymbol: "BDE40N",
            providerReturnType: .totalReturn
        ),
        Definition(
            name: "Eurozone 50",
            symbol: "SX5E",
            market: "Eurozone",
            countryCode: "EU",
            currencyCode: "EUR",
            providerSymbol: "BEZ50N",
            providerReturnType: .totalReturn
        ),
        Definition(
            name: "US Tech 100 (Nasdaq 100)",
            symbol: "NDX",
            market: "United States",
            countryCode: "US",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "XNDX",
            providerReturnType: .totalReturn
        ),
        Definition(
            name: "US 2000 (Russell 2000)",
            symbol: "RUT",
            market: "United States",
            countryCode: "US",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "RUT",
            providerReturnType: .price
        ),
        Definition(
            name: "World Stocks (MSCI World)",
            symbol: "MXWLD",
            market: "Global",
            countryCode: "001",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "MXWLD",
            providerReturnType: .price
        ),
        Definition(
            name: "Emerging Markets (MSCI EM)",
            symbol: "MXEF",
            market: "Emerging Markets",
            countryCode: "EM",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "MXEF",
            providerReturnType: .price
        )

        Definition(
            name: "Dow Jones Commodity Index",
            symbol: "DJCI",
            market: "Global",
            countryCode: "001",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "DJCI",
            providerReturnType: .price
        ),
        Definition(
            name: "Gold",
            symbol: "XAU",
            market: "Commodities · Precious Metals",
            countryCode: "001",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "XAU/USD",
            providerReturnType: .price,
            providerMarket: .commodities
        ),
        Definition(
            name: "Silver",
            symbol: "XAG",
            market: "Commodities · Precious Metals",
            countryCode: "001",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "XAG/USD",
            providerReturnType: .price,
            providerMarket: .commodities
        ),
        Definition(
            name: "Copper",
            symbol: "XCU",
            market: "Commodities · Industrial Metals",
            countryCode: "001",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "XCU/USD",
            providerReturnType: .price,
            providerMarket: .commodities
        ),
        Definition(
            name: "Platinum",
            symbol: "XPT",
            market: "Commodities · Precious Metals",
            countryCode: "001",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "XPT/USD",
            providerReturnType: .price,
            providerMarket: .commodities
        ),
        Definition(
            name: "Palladium",
            symbol: "XPD",
            market: "Commodities · Precious Metals",
            countryCode: "001",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "XPD/USD",
            providerReturnType: .price,
            providerMarket: .commodities
        ),
        Definition(
            name: "Brent Crude Oil",
            symbol: "BCO",
            market: "Commodities · Energy",
            countryCode: "001",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "BCO/USD",
            providerReturnType: .price,
            providerMarket: .commodities
        ),
        Definition(
            name: "WTI Crude Oil",
            symbol: "WTICO",
            market: "Commodities · Energy",
            countryCode: "001",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "WTICO/USD",
            providerReturnType: .price,
            providerMarket: .commodities
        ),
        Definition(
            name: "Natural Gas",
            symbol: "NATGAS",
            market: "Commodities · Energy",
            countryCode: "001",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "NATGAS/USD",
            providerReturnType: .price,
            providerMarket: .commodities
        ),
        Definition(
            name: "Corn",
            symbol: "CORN",
            market: "Commodities · Agriculture",
            countryCode: "001",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "CORN/USD",
            providerReturnType: .price,
            providerMarket: .commodities
        ),
        Definition(
            name: "Soybeans",
            symbol: "SOYBN",
            market: "Commodities · Agriculture",
            countryCode: "001",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "SOYBN/USD",
            providerReturnType: .price,
            providerMarket: .commodities
        ),
        Definition(
            name: "Wheat",
            symbol: "WHEAT",
            market: "Commodities · Agriculture",
            countryCode: "001",
            currencyCode: CurrencyCode.usd,
            providerSymbol: "WHEAT/USD",
            providerReturnType: .price,
            providerMarket: .commodities
        ),
    ]

    static func seedIfNeeded(in context: NSManagedObjectContext) throws {
        for definition in definitions {
            if let existing = try existingIndex(symbol: definition.symbol, in: context) {
                updateProviderSymbol(of: existing, from: definition)
            } else {
                insert(definition, into: context)
            }
        }

        if context.hasChanges {
            try context.save()
        }
    }

    private static func existingIndex(
        symbol: String,
        in context: NSManagedObjectContext
    ) throws -> MarketIndex? {
        let request: NSFetchRequest<MarketIndex> = MarketIndex.fetchRequest()
        request.fetchLimit = 1
        request.predicate = NSPredicate(format: "symbol == %@", symbol)
        return try context.fetch(request).first
    }

    /// Keeps the display ticker separate from London Strategic Edge's index symbol.
    private static func updateProviderSymbol(
        of index: MarketIndex,
        from definition: Definition
    ) {
        if index.providerSymbol != definition.providerSymbol {
            index.providerSymbol = definition.providerSymbol
        }
        if index.providerReturnType != definition.providerReturnType {
            index.providerReturnType = definition.providerReturnType
        }
    }

    private static func insert(
        _ definition: Definition,
        into context: NSManagedObjectContext
    ) {
        _ = MarketIndex(
            context: context,
            name: definition.name,
            symbol: definition.symbol,
            market: definition.market,
            countryCode: definition.countryCode,
            currencyCode: definition.currencyCode,
            providerSymbol: definition.providerSymbol,
            providerReturnType: definition.providerReturnType
        )
    }
}

// MARK: - Observations

/// A dated index level read from a stored price bar.
private struct IndexObservation {
    let date: Date
    let value: Decimal

    /// Matching observations, oldest first.
    static func select(
        from bars: [IndexPriceBar],
        startDate: Date,
        endDate: Date,
        returnType: IndexReturnType,
        sourceIdentifier: String? = nil
    ) -> [IndexObservation] {
        let start = UTCDateBoundary.startOfDay(for: startDate)
        let end = UTCDateBoundary.endExclusive(for: endDate)

        let matching: [IndexObservation] = bars.compactMap { bar in
            guard bar.returnType == returnType,
                  sourceIdentifier == nil || bar.sourceIdentifier == sourceIdentifier,
                  let date = bar.tradingDate,
                  date >= start,
                  date < end,
                  let storedValue = bar.indexValue else {
                return nil
            }

            let value = storedValue.decimalValue
            guard value > .zero else { return nil }

            return IndexObservation(date: date, value: value)
        }

        return matching.sorted { $0.date < $1.date }
    }

    /// Requires observations close to both requested period boundaries.
    /// Seven calendar days allows for weekends and market holidays without
    /// silently comparing different-length periods.
    static func coversRequestedPeriod(
        _ observations: [IndexObservation],
        startDate: Date,
        endDate: Date,
        toleranceInDays: Int = 7
    ) -> Bool {
        guard let first = observations.first,
              let last = observations.last else {
            return false
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let requestedStart = UTCDateBoundary.startOfDay(for: startDate)
        let requestedEnd = UTCDateBoundary.startOfDay(for: endDate)

        guard let latestAcceptableStart = calendar.date(
            byAdding: .day,
            value: toleranceInDays,
            to: requestedStart
        ),
        let earliestAcceptableEnd = calendar.date(
            byAdding: .day,
            value: -toleranceInDays,
            to: requestedEnd
        ) else {
            return false
        }

        return first.date <= latestAcceptableStart
            && last.date >= earliestAcceptableEnd
    }
}

// MARK: - Performance

struct MarketIndexPerformance {
    let startDate: Date
    let endDate: Date
    let startValue: Decimal
    let endValue: Decimal
    let percentageReturn: Decimal
    let returnType: IndexReturnType
}

enum MarketIndexPerformanceCalculator {
    /// Uses the first and last observations in the requested period.
    /// The caller must request a specific return series; price return is
    /// never silently presented as total return.
    static func calculate(
        bars: [IndexPriceBar],
        from startDate: Date,
        through endDate: Date,
        returnType: IndexReturnType
    ) -> MarketIndexPerformance? {
        let selected = IndexObservation.select(
            from: bars,
            startDate: startDate,
            endDate: endDate,
            returnType: returnType
        )

        guard IndexObservation.coversRequestedPeriod(
                  selected,
                  startDate: startDate,
                  endDate: endDate
              ),
              let first = selected.first,
              let last = selected.last,
              first.date < last.date else {
            return nil
        }

        return MarketIndexPerformance(
            startDate: first.date,
            endDate: last.date,
            startValue: first.value,
            endValue: last.value,
            percentageReturn: (last.value / first.value - 1) * 100,
            returnType: returnType
        )
    }
}

// MARK: - Sync

enum MarketIndexSyncError: LocalizedError {
    case currencyMismatch(index: String, expected: String, received: String)

    var errorDescription: String? {
        switch self {
        case .currencyMismatch(let index, let expected, let received):
            return "\(index) returned data in \(received), but the catalogue expects \(expected). No observations were imported."
        }
    }
}

/// A provider-neutral daily observation for a market index.
struct MarketIndexPricePoint {
    let tradingDate: Date
    let indexValue: Decimal
    let currencyCode: String
}

protocol MarketIndexDataProvider {
    var identifier: String { get }
    func fetchDailyIndexPrices(
        symbol: String,
        currencyCode: String,
        market: MarketIndexProviderMarket,
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketIndexPricePoint]
}

/// One index that could not be updated, with the reason shown to the user.
struct MarketIndexSyncFailure: Equatable {
    let indexName: String
    let message: String
}

/// The outcome of a sync across several indices. A failing index is recorded
/// here rather than stopping the indices that follow it.
struct MarketIndexSyncResult: Equatable {
    var importedCount = 0
    var failures: [MarketIndexSyncFailure] = []

    /// Nil when every index updated.
    var failureSummary: String? {
        guard !failures.isEmpty else { return nil }
        return failures
            .map { "\($0.indexName): \($0.message)" }
            .joined(separator: " ")
    }
}

/// Imports the configured price or genuine total-return series without creating
/// Stock, Holding or TradeTransaction records.
struct MarketIndexSyncService {
    private struct Target {
        let objectID: NSManagedObjectID
        let name: String
        let symbol: String
        let currencyCode: String
        let returnType: IndexReturnType
        let providerMarket: MarketIndexProviderMarket
    }

    func synchronise(
        indices: [MarketIndex],
        from startDate: Date,
        through endDate: Date,
        using provider: MarketIndexDataProvider,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date()
    ) async throws -> MarketIndexSyncResult {
        var result = MarketIndexSyncResult()
        guard startDate <= endDate else { return result }

        let targets = try await context.perform {
            indices.compactMap { target(for: $0) }
        }

        for target in targets {
            do {
                let points = try await provider.fetchDailyIndexPrices(
                    symbol: target.symbol,
                    currencyCode: target.currencyCode,
                    market: target.providerMarket,
                    from: startDate,
                    through: endDate
                )

                result.importedCount += try await context.perform {
                    try store(
                        points,
                        for: target,
                        sourceIdentifier: provider.identifier,
                        fetchedAt: fetchedAt,
                        in: context
                    )
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // One index failing (unsupported symbol, no data on the plan,
                // currency mismatch) must not stop the indices that follow it.
                result.failures.append(
                    MarketIndexSyncFailure(
                        indexName: target.name,
                        message: error.localizedDescription
                    )
                )
            }
        }

        return result
    }

    private func target(for index: MarketIndex) -> Target? {
        guard let symbol = index.providerSymbol, !symbol.isEmpty,
              let currencyCode = index.currencyCode, !currencyCode.isEmpty else {
            return nil
        }
        return Target(
            objectID: index.objectID,
            name: index.name ?? symbol,
            symbol: symbol,
            currencyCode: currencyCode,
            returnType: index.providerReturnType,
            providerMarket: index.market?.hasPrefix("Commodities") == true ? .commodities : .indices
        )
    }

    /// Must be called on the context's queue.
    private func store(
        _ points: [MarketIndexPricePoint],
        for target: Target,
        sourceIdentifier: String,
        fetchedAt: Date,
        in context: NSManagedObjectContext
    ) throws -> Int {
        guard let index = try context.existingObject(with: target.objectID) as? MarketIndex else {
            return 0
        }

        for point in points where point.indexValue > .zero {
            try validateCurrency(of: point, for: target)
        }

        var changedCount = 0
        for point in points where point.indexValue > .zero {
            try upsert(
                point,
                for: index,
                sourceIdentifier: sourceIdentifier,
                fetchedAt: fetchedAt,
                returnType: target.returnType,
                in: context
            )
            changedCount += 1
        }

        if context.hasChanges {
            try context.save()
        }
        return changedCount
    }

    private func validateCurrency(
        of point: MarketIndexPricePoint,
        for target: Target
    ) throws {
        let received = MarketDataCurrencyCode.normalized(point.currencyCode)
        let expected = MarketDataCurrencyCode.normalized(target.currencyCode)

        guard received == expected else {
            throw MarketIndexSyncError.currencyMismatch(
                index: target.symbol,
                expected: expected,
                received: received
            )
        }
    }

    private func upsert(
        _ point: MarketIndexPricePoint,
        for index: MarketIndex,
        sourceIdentifier: String,
        fetchedAt: Date,
        returnType: IndexReturnType,
        in context: NSManagedObjectContext
    ) throws {
        let day = UTCDateBoundary.startOfDay(for: point.tradingDate)
        let request: NSFetchRequest<IndexPriceBar> = IndexPriceBar.fetchRequest()
        request.fetchLimit = 1
        request.predicate = NSPredicate(
            format: "marketIndex == %@ AND tradingDate == %@ AND returnTypeRawValue == %@",
            index,
            day as NSDate,
            returnType.rawValue
        )

        if let existing = try context.fetch(request).first {
            existing.indexValue = NSDecimalNumber(decimal: point.indexValue)
            existing.sourceIdentifier = sourceIdentifier
            existing.fetchedAt = fetchedAt
        } else {
            _ = IndexPriceBar(
                context: context,
                marketIndex: index,
                tradingDate: day,
                indexValue: point.indexValue,
                returnType: returnType,
                sourceIdentifier: sourceIdentifier,
                fetchedAt: fetchedAt
            )
        }
    }
}

// MARK: - Refresh (index prices + FX)

enum MarketIndexRefreshError: LocalizedError {
    case missingAPIKey

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Save a London Strategic Edge API key in Data settings before refreshing market indices."
        }
    }
}

/// Downloads index prices and the FX history needed to convert them to GBP,
/// then saves. Shared by every screen that offers a benchmark refresh.
struct MarketIndexRefreshService {
    func refresh(
        indices: [MarketIndex],
        from startDate: Date,
        through endDate: Date,
        in context: NSManagedObjectContext
    ) async throws -> MarketIndexSyncResult {
        guard let key = try MarketDataCredentialStore.credential(for: .londonStrategicEdge),
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MarketIndexRefreshError.missingAPIKey
        }

        let provider = LondonStrategicEdgeProvider(apiKey: key)
        let result = try await MarketIndexSyncService().synchronise(
            indices: indices,
            from: startDate,
            through: endDate,
            using: provider,
            in: context
        )

        let fxRequests = await context.perform {
            Self.fxRequests(for: indices, from: startDate, through: endDate)
        }
        try await ExchangeRatePreparationService().prepareRates(
            for: fxRequests,
            in: context
        )

        try await context.perform {
            if context.hasChanges {
                try context.save()
            }
        }
        return result
    }

    /// The distinct benchmark indices linked to the given portfolios.
    static func benchmarkIndices(for portfolios: [Portfolio]) -> [MarketIndex] {
        var indexByID: [UUID: MarketIndex] = [:]
        for portfolio in portfolios {
            let links = portfolio.benchmarks?.allObjects as? [PortfolioBenchmark] ?? []
            for link in links {
                guard let index = link.marketIndex, let id = index.id else { continue }
                indexByID[id] = index
            }
        }
        return indexByID.values.sorted {
            ($0.name ?? $0.symbol ?? "") < ($1.name ?? $1.symbol ?? "")
        }
    }

    /// One FX request per foreign-currency index observation in the window.
    static func fxRequests(
        for indices: [MarketIndex],
        from startDate: Date,
        through endDate: Date
    ) -> Set<HistoricalExchangeRateRequest> {
        var requests = Set<HistoricalExchangeRateRequest>()

        for index in indices {
            let currency = MarketDataCurrencyCode.normalized(index.currencyCode ?? CurrencyCode.gbp)
            guard currency != CurrencyCode.gbp else { continue }

            let bars = index.priceBars?.allObjects as? [IndexPriceBar] ?? []
            for bar in bars {
                guard bar.returnType == index.providerReturnType,
                      let date = bar.tradingDate,
                      date >= startDate,
                      date <= endDate else {
                    continue
                }
                requests.insert(
                    HistoricalExchangeRateRequest(currencyCode: currency, date: date)
                )
            }
        }

        return requests
    }
}

// MARK: - GBP chart series

struct MarketIndexChartPoint: Identifiable {
    let date: Date
    let value: Double

    var id: Date { date }
}

/// Converts daily index levels into a GBP-denominated percentage-return series.
/// Every point is rebased to the first available observation in the selected
/// period. USD indices require a historical USD/GBP rate for each observation.
struct MarketIndexGBPChartSeries: Identifiable {
    let name: String
    let points: [MarketIndexChartPoint]
    let percentageReturn: Decimal
    let returnType: IndexReturnType

    var id: String { name }

    static func build(
        name: String,
        currencyCode: String,
        bars: [IndexPriceBar],
        returnType: IndexReturnType,
        from startDate: Date,
        through endDate: Date,
        in context: NSManagedObjectContext
    ) -> MarketIndexGBPChartSeries? {
        let selected = IndexObservation.select(
            from: bars,
            startDate: startDate,
            endDate: endDate,
            returnType: returnType,
            sourceIdentifier: "london-strategic-edge"
        )

        let converted = convertToGBP(selected, currencyCode: currencyCode, in: context)

        // Do not compare a partial FX-converted series: missing start/end
        // exchange rates would make the benchmark period differ from the portfolio.
        guard converted.count == selected.count,
              IndexObservation.coversRequestedPeriod(
                  selected,
                  startDate: startDate,
                  endDate: endDate
              ),
              let first = converted.first,
              let last = converted.last,
              (first.date < last.date),
              first.value > .zero else {
            return nil
        }

        let points = converted.map { observation in
            let change = (observation.value / first.value - 1) * 100
            return MarketIndexChartPoint(
                date: observation.date,
                value: NSDecimalNumber(decimal: change).doubleValue
            )
        }

        return MarketIndexGBPChartSeries(
            name: name,
            points: points,
            percentageReturn: (last.value / first.value - 1) * 100,
            returnType: returnType
        )
    }

    /// Observations with no available exchange rate are omitted.
    private static func convertToGBP(
        _ observations: [IndexObservation],
        currencyCode: String,
        in context: NSManagedObjectContext
    ) -> [IndexObservation] {
        let currency = MarketDataCurrencyCode.normalized(currencyCode)
        if currency == CurrencyCode.gbp {
            return observations
        }

        let lookup = ExchangeRateLookupService()
        return observations.compactMap { observation in
            guard let rate = try? lookup.rate(
                from: currency,
                to: CurrencyCode.gbp,
                on: observation.date,
                in: context
            ), rate > .zero else {
                return nil
            }
            return IndexObservation(date: observation.date, value: observation.value * rate)
        }
    }
}
