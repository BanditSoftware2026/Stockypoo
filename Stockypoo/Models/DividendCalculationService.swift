import Foundation
import CoreData

enum DividendCalculationError: Error, LocalizedError, Equatable {
    case missingDividendDetails
    case invalidTradeQuantity
    case invalidExchangeRate
    case invalidTaxRate
    case combinedTaxRatesExceedOne

    var errorDescription: String? {
        switch self {
        case .missingDividendDetails:
            return "The dividend event is missing required details."
        case .invalidTradeQuantity:
            return "A completed trade has an invalid quantity."
        case .invalidExchangeRate:
            return "The exchange rate to GBP must be greater than zero."
        case .invalidTaxRate:
            return "Tax rates must be between zero and one."
        case .combinedTaxRatesExceedOne:
            return "Withholding tax and estimated dividend tax cannot exceed the gross dividend."
        }
    }
}

/// The calculated entitlement and simulated cash amounts for one portfolio dividend.
struct DividendCalculation {
    let portfolioID: UUID
    let stockID: UUID
    let dividendEventID: UUID
    let exDate: Date
    let paymentDate: Date?
    let currencyCode: String
    let amountPerShare: Decimal
    let sharesHeld: Decimal
    let grossAmount: Decimal
    let exchangeRateToGBP: Decimal
    let grossAmountGBP: Decimal
    let withholdingTaxGBP: Decimal
    let estimatedDividendTaxGBP: Decimal
    let netAmountGBP: Decimal
}

/// Calculates a portfolio's dividend entitlement from its completed trade history.
///
/// Call this service on the managed-object context's queue. It does not create
/// DividendRecord or TaxTransaction objects and does not change portfolio cash.
/// Trades executed on the ex-dividend date are excluded: shares must have been
/// held before that date in this simplified simulation.
struct DividendCalculationService {

    func calculate(
        event: MarketDividendEvent,
        for portfolio: Portfolio,
        exchangeRateToGBP: Decimal,
        withholdingTaxRate: Decimal = 0,
        estimatedDividendTaxRate: Decimal = 0,
        in context: NSManagedObjectContext
    ) throws -> DividendCalculation {

        guard let eventID = event.id,
              let exDate = event.exDate,
              let stock = event.stock,
              let stockID = stock.id,
              let portfolioID = portfolio.id,
              let currencyCode = event.currencyCode,
              !currencyCode.isEmpty,
              (event.amountPerShare ?? .zero).decimalValue > .zero else {
            throw DividendCalculationError.missingDividendDetails
        }

        guard exchangeRateToGBP > .zero else {
            throw DividendCalculationError.invalidExchangeRate
        }

        guard (0...1).contains(withholdingTaxRate),
              (0...1).contains(estimatedDividendTaxRate) else {
            throw DividendCalculationError.invalidTaxRate
        }

        guard withholdingTaxRate + estimatedDividendTaxRate <= 1 else {
            throw DividendCalculationError.combinedTaxRatesExceedOne
        }

        let request = NSFetchRequest<TradeTransaction>(entityName: "TradeTransaction")
        request.predicate = NSPredicate(
            format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@ AND executedAt < %@",
            portfolio,
            stock,
            TransactionStatus.completed.rawValue,
            exDate as NSDate
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "executedAt", ascending: true)
        ]

        let trades = try context.fetch(request)
        var sharesHeld: Decimal = .zero

        for trade in trades {
            let quantity = (trade.quantity ?? .zero).decimalValue
            guard quantity > .zero else {
                throw DividendCalculationError.invalidTradeQuantity
            }

            switch trade.tradeType {
            case .buy:
                sharesHeld += quantity
            case .sell:
                sharesHeld -= quantity
            }
        }

        guard sharesHeld >= .zero else {
            throw DividendCalculationError.invalidTradeQuantity
        }

        let amountPerShare = (event.amountPerShare ?? .zero).decimalValue
        let grossAmount = sharesHeld * amountPerShare
        let grossAmountGBP = grossAmount * exchangeRateToGBP
        let withholdingTaxGBP = grossAmountGBP * withholdingTaxRate
        let estimatedDividendTaxGBP = grossAmountGBP * estimatedDividendTaxRate
        let netAmountGBP = grossAmountGBP
            - withholdingTaxGBP
            - estimatedDividendTaxGBP

        return DividendCalculation(
            portfolioID: portfolioID,
            stockID: stockID,
            dividendEventID: eventID,
            exDate: exDate,
            paymentDate: event.paymentDate,
            currencyCode: currencyCode.uppercased(),
            amountPerShare: amountPerShare,
            sharesHeld: sharesHeld,
            grossAmount: grossAmount,
            exchangeRateToGBP: exchangeRateToGBP,
            grossAmountGBP: grossAmountGBP,
            withholdingTaxGBP: withholdingTaxGBP,
            estimatedDividendTaxGBP: estimatedDividendTaxGBP,
            netAmountGBP: netAmountGBP
        )
    }
}
