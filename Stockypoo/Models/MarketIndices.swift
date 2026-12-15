import Foundation
import CoreData

// Core Data's Category/Extension code generation supplies the Objective-C
// accessors at runtime. These non-Objective-C Swift properties expose them to
// Swift without relying on generated Swift declarations being visible to the
// compiler.
@objc(MarketIndex)
public class MarketIndex: NSManagedObject {
    @nonobjc var id: UUID? {
        get { value(forKey: "id") as? UUID }
        set { setValue(newValue, forKey: "id") }
    }
    @nonobjc var name: String? {
        get { value(forKey: "name") as? String }
        set { setValue(newValue, forKey: "name") }
    }
    @nonobjc var symbol: String? {
        get { value(forKey: "symbol") as? String }
        set { setValue(newValue, forKey: "symbol") }
    }
    @nonobjc var market: String? {
        get { value(forKey: "market") as? String }
        set { setValue(newValue, forKey: "market") }
    }
    @nonobjc var countryCode: String? {
        get { value(forKey: "countryCode") as? String }
        set { setValue(newValue, forKey: "countryCode") }
    }
    @nonobjc var currencyCode: String? {
        get { value(forKey: "currencyCode") as? String }
        set { setValue(newValue, forKey: "currencyCode") }
    }
    @nonobjc var providerSymbol: String? {
        get { value(forKey: "providerSymbol") as? String }
        set { setValue(newValue, forKey: "providerSymbol") }
    }
    @nonobjc var isActive: Bool {
        get { (value(forKey: "isActive") as? NSNumber)?.boolValue ?? false }
        set { setValue(NSNumber(value: newValue), forKey: "isActive") }
    }
}

@objc(IndexPriceBar)
public class IndexPriceBar: NSManagedObject {
    @nonobjc var id: UUID? {
        get { value(forKey: "id") as? UUID }
        set { setValue(newValue, forKey: "id") }
    }
    @nonobjc var tradingDate: Date? {
        get { value(forKey: "tradingDate") as? Date }
        set { setValue(newValue, forKey: "tradingDate") }
    }
    @nonobjc var indexValue: NSDecimalNumber? {
        get { value(forKey: "indexValue") as? NSDecimalNumber }
        set { setValue(newValue, forKey: "indexValue") }
    }
    @nonobjc var returnTypeRawValue: String? {
        get { value(forKey: "returnTypeRawValue") as? String }
        set { setValue(newValue, forKey: "returnTypeRawValue") }
    }
    @nonobjc var sourceIdentifier: String? {
        get { value(forKey: "sourceIdentifier") as? String }
        set { setValue(newValue, forKey: "sourceIdentifier") }
    }
    @nonobjc var fetchedAt: Date? {
        get { value(forKey: "fetchedAt") as? Date }
        set { setValue(newValue, forKey: "fetchedAt") }
    }
    @nonobjc var marketIndex: MarketIndex? {
        get { value(forKey: "marketIndex") as? MarketIndex }
        set { setValue(newValue, forKey: "marketIndex") }
    }
}

@objc(PortfolioBenchmark)
public class PortfolioBenchmark: NSManagedObject {
    @nonobjc var id: UUID? {
        get { value(forKey: "id") as? UUID }
        set { setValue(newValue, forKey: "id") }
    }
    @nonobjc var addedAt: Date? {
        get { value(forKey: "addedAt") as? Date }
        set { setValue(newValue, forKey: "addedAt") }
    }
    @nonobjc var portfolio: Portfolio? {
        get { value(forKey: "portfolio") as? Portfolio }
        set { setValue(newValue, forKey: "portfolio") }
    }
    @nonobjc var marketIndex: MarketIndex? {
        get { value(forKey: "marketIndex") as? MarketIndex }
        set { setValue(newValue, forKey: "marketIndex") }
    }
}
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
