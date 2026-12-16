import Foundation
import CoreData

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

extension MarketIndex {
    convenience init(
        context: NSManagedObjectContext,
        name: String,
        symbol: String,
        market: String,
        countryCode: String,
        currencyCode: String,
        providerSymbol: String
    ) {
        self.init(context: context)
        id = UUID()
        self.name = name
        self.symbol = symbol
        self.market = market
        self.countryCode = countryCode
        self.currencyCode = currencyCode
        self.providerSymbol = providerSymbol
        isActive = true
    }
}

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
        id = UUID()
        self.marketIndex = marketIndex
        self.tradingDate = UTCDateBoundary.startOfDay(for: tradingDate)
        self.indexValue = NSDecimalNumber(decimal: indexValue)
        returnTypeRawValue = returnType.rawValue
        self.sourceIdentifier = sourceIdentifier
        self.fetchedAt = fetchedAt
    }

    var returnType: IndexReturnType {
        IndexReturnType(rawValue: returnTypeRawValue ?? "") ?? .price
    }
}

extension PortfolioBenchmark {
    convenience init(
        context: NSManagedObjectContext,
        portfolio: Portfolio,
        marketIndex: MarketIndex
    ) {
        self.init(context: context)
        id = UUID()
        addedAt = Date()
        self.portfolio = portfolio
        self.marketIndex = marketIndex
    }
}

/// Initial reference catalogue. Provider symbols are deliberately kept
/// separate from display symbols so provider-specific mappings can change.
enum MarketIndexCatalogueSeeder {
    static func seedIfNeeded(in context: NSManagedObjectContext) throws {
        let definitions: [(String, String, String, String, String, String)] = [
            ("FTSE 100", "UKX", "London", "GB", "GBP", "FTSE"),
            ("S&P 500", "SPX", "United States", "US", "USD", "SPX"),
            ("NASDAQ Composite", "IXIC", "United States", "US", "USD", "IXIC")
        ]

        for definition in definitions {
            let request = NSFetchRequest<MarketIndex>(entityName: "MarketIndex")
            request.fetchLimit = 1
            request.predicate = NSPredicate(format: "symbol == %@", definition.1)
            if let existing = try context.fetch(request).first {
                // Keep the display ticker separate from Twelve Data's index symbol.
                if existing.providerSymbol != definition.5 {
                    existing.providerSymbol = definition.5
                }
                continue
            }

            _ = MarketIndex(
                context: context,
                name: definition.0,
                symbol: definition.1,
                market: definition.2,
                countryCode: definition.3,
                currencyCode: definition.4,
                providerSymbol: definition.5
            )
        }

        if context.hasChanges {
            try context.save()
        }
    }
}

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
        let startBoundary = UTCDateBoundary.startOfDay(for: startDate)
        let endBoundary = UTCDateBoundary.endExclusive(for: endDate)
        let selected = bars
            .filter {
                $0.returnType == returnType
                    && ($0.tradingDate ?? .distantPast) >= startBoundary
                    && ($0.tradingDate ?? .distantFuture) < endBoundary
            }
            .sorted { ($0.tradingDate ?? .distantPast) < ($1.tradingDate ?? .distantPast) }

        guard let first = selected.first,
              let last = selected.last,
              let firstDate = first.tradingDate,
              let lastDate = last.tradingDate,
              firstDate < lastDate else {
            return nil
        }

        let firstValue = (first.indexValue ?? .zero).decimalValue
        let lastValue = (last.indexValue ?? .zero).decimalValue
        guard firstValue > .zero else { return nil }

        return MarketIndexPerformance(
            startDate: firstDate,
            endDate: lastDate,
            startValue: firstValue,
            endValue: lastValue,
            percentageReturn: (lastValue / firstValue - 1) * 100,
            returnType: returnType
        )
    }
}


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
        from startDate: Date,
        through endDate: Date
    ) async throws -> [MarketIndexPricePoint]
}

/// Imports price-return observations without creating Stock, Holding or
/// TradeTransaction records. Total-return data is only imported by a future
/// provider adapter that can positively identify a genuine total-return series.
struct MarketIndexSyncService {

    func synchronise(
        indices: [MarketIndex],
        from startDate: Date,
        through endDate: Date,
        using provider: MarketIndexDataProvider,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date()
    ) async throws -> Int {
        guard startDate <= endDate else { return 0 }

        let identities = try await context.perform {
            indices.compactMap { index -> (NSManagedObjectID, String, String)? in
                guard let symbol = index.providerSymbol, !symbol.isEmpty,
                      let currency = index.currencyCode, !currency.isEmpty else {
                    return nil
                }
                return (index.objectID, symbol, currency)
            }
        }

        var importedCount = 0
        for (objectID, symbol, currencyCode) in identities {
            let points = try await provider.fetchDailyIndexPrices(
                symbol: symbol,
                currencyCode: currencyCode,
                from: startDate,
                through: endDate
            )

            importedCount += try await context.perform {
                guard let index = try context.existingObject(with: objectID) as? MarketIndex else {
                    return 0
                }

                var changedCount = 0
                for point in points where point.indexValue > .zero {
                    let receivedCurrency = MarketDataCurrencyCode.normalized(point.currencyCode)
                    let expectedCurrency = MarketDataCurrencyCode.normalized(currencyCode)
                    guard receivedCurrency == expectedCurrency else {
                        throw MarketIndexSyncError.currencyMismatch(
                            index: symbol,
                            expected: expectedCurrency,
                            received: receivedCurrency
                        )
                    }

                    let day = UTCDateBoundary.startOfDay(for: point.tradingDate)
                    let request = NSFetchRequest<IndexPriceBar>(entityName: "IndexPriceBar")
                    request.fetchLimit = 1
                    request.predicate = NSPredicate(
                        format: "marketIndex == %@ AND tradingDate == %@ AND returnTypeRawValue == %@",
                        index,
                        day as NSDate,
                        IndexReturnType.price.rawValue
                    )

                    let bar = try context.fetch(request).first
                        ?? IndexPriceBar(
                            context: context,
                            marketIndex: index,
                            tradingDate: day,
                            indexValue: point.indexValue,
                            returnType: .price,
                            sourceIdentifier: provider.identifier,
                            fetchedAt: fetchedAt
                        )
                    bar.marketIndex = index
                    bar.tradingDate = day
                    bar.indexValue = NSDecimalNumber(decimal: point.indexValue)
                    bar.returnTypeRawValue = IndexReturnType.price.rawValue
                    bar.sourceIdentifier = provider.identifier
                    bar.fetchedAt = fetchedAt
                    changedCount += 1
                }

                if context.hasChanges {
                    try context.save()
                }
                return changedCount
            }
        }

        return importedCount
    }
}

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
        from startDate: Date,
        through endDate: Date,
        in context: NSManagedObjectContext
    ) -> MarketIndexGBPChartSeries? {
        let start = UTCDateBoundary.startOfDay(for: startDate)
        let end = UTCDateBoundary.endExclusive(for: endDate)
        let selected = bars
            .filter {
                $0.returnType == .price
                    && ($0.tradingDate ?? .distantPast) >= start
                    && ($0.tradingDate ?? .distantFuture) < end
                    && ($0.indexValue ?? .zero).decimalValue > .zero
            }
            .sorted { ($0.tradingDate ?? .distantPast) < ($1.tradingDate ?? .distantPast) }

        let currency = MarketDataCurrencyCode.normalized(currencyCode)
        let lookup = ExchangeRateLookupService()
        let converted: [(Date, Decimal)] = selected.compactMap { bar in
            guard let date = bar.tradingDate,
                  let level = bar.indexValue?.decimalValue else {
                return nil
            }

            let gbpRate: Decimal
            if currency == "GBP" {
                gbpRate = 1
            } else {
                guard let rate = try? lookup.rate(
                    from: currency,
                    to: "GBP",
                    on: date,
                    in: context
                ) else {
                    return nil
                }
                gbpRate = rate
            }
            return (date, level * gbpRate)
        }

        // Do not compare a partial FX-converted series: missing start/end
        // exchange rates would make the benchmark period differ from the portfolio.
        guard converted.count == selected.count,
              let first = converted.first,
              let last = converted.last,
              first.0 < last.0,
              first.1 > .zero else {
            return nil
        }

        let points = converted.map { date, value in
            MarketIndexChartPoint(
                date: date,
                value: NSDecimalNumber(
                    decimal: (value / first.1 - 1) * 100
                ).doubleValue
            )
        }

        return MarketIndexGBPChartSeries(
            name: name,
            points: points,
            percentageReturn: (last.1 / first.1 - 1) * 100,
            returnType: .price
        )
    }
}
