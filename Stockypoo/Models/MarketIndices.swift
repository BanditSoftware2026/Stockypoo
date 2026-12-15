import Foundation
import CoreData

// Core Data generates the @NSManaged properties from StockypooV8.xcdatamodel.
@objc(MarketIndex)
public class MarketIndex: NSManagedObject {
    @NSManaged public var id: UUID?
    @NSManaged public var name: String?
    @NSManaged public var symbol: String?
    @NSManaged public var market: String?
    @NSManaged public var countryCode: String?
    @NSManaged public var currencyCode: String?
    @NSManaged public var providerSymbol: String?
    @NSManaged public var isActive: Bool
    @NSManaged public var priceBars: NSSet?
    @NSManaged public var portfolioBenchmarks: NSSet?
}

@objc(IndexPriceBar)
public class IndexPriceBar: NSManagedObject {
    @NSManaged public var id: UUID?
    @NSManaged public var tradingDate: Date?
    @NSManaged public var indexValue: NSDecimalNumber?
    @NSManaged public var returnTypeRawValue: String?
    @NSManaged public var sourceIdentifier: String?
    @NSManaged public var fetchedAt: Date?
    @NSManaged public var marketIndex: MarketIndex?
}

@objc(PortfolioBenchmark)
public class PortfolioBenchmark: NSManagedObject {
    @NSManaged public var id: UUID?
    @NSManaged public var addedAt: Date?
    @NSManaged public var portfolio: Portfolio?
    @NSManaged public var marketIndex: MarketIndex?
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
            ("FTSE 100", "UKX", "London", "GB", "GBP", "UKX"),
            ("S&P 500", "SPX", "United States", "US", "USD", "SPX"),
            ("NASDAQ Composite", "IXIC", "United States", "US", "USD", "IXIC")
        ]

        for definition in definitions {
            let request = NSFetchRequest<MarketIndex>(entityName: "MarketIndex")
            request.fetchLimit = 1
            request.predicate = NSPredicate(format: "symbol == %@", definition.1)
            guard try context.fetch(request).isEmpty else { continue }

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
              let lastDate = last.tradingDate else {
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
