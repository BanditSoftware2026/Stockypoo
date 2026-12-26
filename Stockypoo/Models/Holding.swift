import Foundation
import CoreData

// A Holding links a Portfolio to a Stock through Core Data relationships.
extension Holding {

    /// Opening date for a manually entered or imported starting position.
    var openingBalanceDate: Date? {
        get { value(forKey: "openingBalanceAsOf") as? Date }
        set {
            setValue(
                newValue.map { UTCDateBoundary.localCalendarDayAsUTC(for: $0) },
                forKey: "openingBalanceAsOf"
            )
        }
    }

    /// Immutable quantity at the reviewed opening-balance date, before later trades.
    var openingBalanceQuantityDecimal: Decimal? {
        get { (value(forKey: "openingBalanceQuantity") as? NSDecimalNumber)?.decimalValue }
        set {
            setValue(
                newValue.map { NSDecimalNumber(decimal: $0) },
                forKey: "openingBalanceQuantity"
            )
        }
    }

    /// Cost basis attached to the immutable opening quantity.
    var openingBalanceCostBasisGBPDecimal: Decimal? {
        get { (value(forKey: "openingBalanceCostBasisGBP") as? NSDecimalNumber)?.decimalValue }
        set {
            setValue(
                newValue.map { NSDecimalNumber(decimal: $0) },
                forKey: "openingBalanceCostBasisGBP"
            )
        }
    }

    /// True until the user has checked the migration-estimated opening date.
    var needsOpeningBalanceDateReview: Bool {
        get { (value(forKey: "openingBalanceDateNeedsReview") as? NSNumber)?.boolValue ?? false }
        set { setValue(NSNumber(value: newValue), forKey: "openingBalanceDateNeedsReview") }
    }

    convenience init(
        context: NSManagedObjectContext,
        portfolio: Portfolio,
        stock: Stock,
        quantity: Decimal = 0,
        averageCostPerShareGBP: Decimal = 0,
        openingBalanceAsOf: Date = Date()
    ) {
        self.init(context: context)
        id = UUID()
        self.portfolio = portfolio
        self.stock = stock
        self.quantity = NSDecimalNumber(decimal: quantity)
        self.averageCostPerShareGBP = NSDecimalNumber(decimal: averageCostPerShareGBP)
        let openingCostBasis = quantity * averageCostPerShareGBP
        totalCostBasisGBP = NSDecimalNumber(decimal: openingCostBasis)
        openingBalanceQuantityDecimal = quantity
        openingBalanceCostBasisGBPDecimal = openingCostBasis
        self.openingBalanceDate = UTCDateBoundary.localCalendarDayAsUTC(for: openingBalanceAsOf)
        needsOpeningBalanceDateReview = false
        updatedAt = Date()
    }
}

/// Rebuilds stored Holding values from the immutable trade ledger and split history.
/// This is deliberately a projection: it can be run repeatedly without applying
/// the same split twice. Holdings without completed trades are left untouched
/// because their acquisition dates are not represented in the trade ledger.
struct HoldingPositionProjectionService {

    @discardableResult
    func synchronise(for stock: Stock, in context: NSManagedObjectContext) throws -> Int {
        let holdingRequest: NSFetchRequest<Holding> = Holding.fetchRequest()
        holdingRequest.predicate = NSPredicate(format: "stock == %@", stock)
        let holdings = try context.fetch(holdingRequest)

        var updatedCount = 0

        for holding in holdings {
            guard let portfolio = holding.portfolio else { continue }

            let tradeRequest: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
            tradeRequest.predicate = NSPredicate(
                format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@",
                portfolio,
                stock,
                TransactionStatus.completed.rawValue
            )

            guard try context.count(for: tradeRequest) > 0 else {
                continue
            }

            let summary = try RealisedGainLossService().calculate(
                for: portfolio,
                stock: stock,
                in: context
            )

            holding.quantity = NSDecimalNumber(decimal: summary.endingQuantity)
            holding.totalCostBasisGBP = NSDecimalNumber(
                decimal: summary.endingCostBasisGBP
            )
            holding.averageCostPerShareGBP = NSDecimalNumber(
                decimal: summary.endingQuantity > .zero
                    ? summary.endingCostBasisGBP / summary.endingQuantity
                    : .zero
            )
            holding.updatedAt = Date()
            updatedCount += 1
        }

        return updatedCount
    }
}
