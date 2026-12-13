import Foundation
import CoreData

enum InvestmentPurchaseError: Error, LocalizedError {
    case archivedPortfolio
    case invalidQuantity
    case invalidPrice
    case invalidExchangeRate
    case insufficientCash(required: Decimal, available: Decimal)
    case missingIdentity

    var errorDescription: String? {
        switch self {
        case .archivedPortfolio:
            return "An archived portfolio cannot make new purchases."
        case .invalidQuantity:
            return "Enter a quantity greater than zero."
        case .invalidPrice:
            return "A valid market price is not available."
        case .invalidExchangeRate:
            return "Enter a valid exchange rate greater than zero."
        case .insufficientCash(let required, let available):
            return "This purchase requires £\(required.formatted()) but the portfolio has only £\(available.formatted()) available."
        case .missingIdentity:
            return "The portfolio or investment is missing required information."
        }
    }
}

struct InvestmentPurchaseResult {
    let transaction: TradeTransaction
    let holding: Holding
    let banditFeeGBP: Decimal
    let totalCostGBP: Decimal
}

/// Records a simulated buy, updates cash and the pooled holding cost basis,
/// and credits the 0.50% transaction fee to Bandit Bank.
struct InvestmentPurchaseService {
    let banditFeeRate: Decimal

    init(banditFeeRate: Decimal = 0.005) {
        self.banditFeeRate = banditFeeRate
    }

    func purchase(
        stock: Stock,
        for portfolio: Portfolio,
        quantity: Decimal,
        pricePerShare: Decimal,
        exchangeRateToGBP: Decimal,
        marketPriceAsOf: Date,
        in context: NSManagedObjectContext
    ) throws -> InvestmentPurchaseResult {

        guard !portfolio.isArchived else {
            throw InvestmentPurchaseError.archivedPortfolio
        }
        guard quantity > .zero else {
            throw InvestmentPurchaseError.invalidQuantity
        }
        guard pricePerShare > .zero else {
            throw InvestmentPurchaseError.invalidPrice
        }
        guard exchangeRateToGBP > .zero else {
            throw InvestmentPurchaseError.invalidExchangeRate
        }
        guard let stockID = stock.id,
              let portfolioID = portfolio.id else {
            throw InvestmentPurchaseError.missingIdentity
        }

        let grossValueGBP = quantity * pricePerShare * exchangeRateToGBP
        let feeGBP = grossValueGBP * banditFeeRate
        let totalCostGBP = grossValueGBP + feeGBP
        let availableCash = portfolio.availableCashGBP

        guard totalCostGBP <= availableCash else {
            throw InvestmentPurchaseError.insufficientCash(
                required: totalCostGBP,
                available: availableCash
            )
        }

        let holdingRequest = NSFetchRequest<Holding>(entityName: "Holding")
        holdingRequest.fetchLimit = 1
        holdingRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND stock == %@",
            portfolio,
            stock
        )

        let holding = try context.fetch(holdingRequest).first
            ?? Holding(context: context, portfolio: portfolio, stock: stock)

        let tradeCountRequest = NSFetchRequest<TradeTransaction>(entityName: "TradeTransaction")
        tradeCountRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@",
            portfolio,
            stock,
            TransactionStatus.completed.rawValue
        )
        let hasTradeHistory = try context.count(for: tradeCountRequest) > 0

        let existingHistory = try RealisedGainLossService().calculate(
            for: portfolio,
            stock: stock,
            in: context
        )

        // A manually/opening holding may have no trade ledger yet. Preserve that
        // stored balance instead of replacing it with zero on the first purchase.
        let oldQuantity = hasTradeHistory
            ? existingHistory.endingQuantity
            : (holding.quantity ?? .zero).decimalValue
        let oldCostBasis = hasTradeHistory
            ? existingHistory.endingCostBasisGBP
            : (holding.totalCostBasisGBP ?? .zero).decimalValue

        let newQuantity = oldQuantity + quantity
        let newCostBasis = oldCostBasis + totalCostGBP

        let transaction = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: .buy,
            quantity: quantity,
            pricePerShare: pricePerShare,
            tradeCurrencyCode: stock.currencyCode ?? "GBP",
            exchangeRateToGBP: exchangeRateToGBP,
            banditFeeGBP: feeGBP,
            marketPriceAsOf: marketPriceAsOf
        )

        _ = BanditBankEntry(
            context: context,
            transactionID: transaction.id ?? UUID(),
            portfolio: portfolio,
            transactionValueGBP: grossValueGBP,
            feeRate: banditFeeRate,
            feeAmountGBP: feeGBP,
            transaction: transaction
        )

        holding.quantity = NSDecimalNumber(decimal: newQuantity)
        holding.totalCostBasisGBP = NSDecimalNumber(decimal: newCostBasis)
        holding.averageCostPerShareGBP = NSDecimalNumber(
            decimal: newCostBasis / newQuantity
        )
        holding.updatedAt = Date()

        portfolio.cashBalanceGBP = NSDecimalNumber(
            decimal: (portfolio.cashBalanceGBP ?? .zero).decimalValue - totalCostGBP
        )

        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }

        _ = stockID
        _ = portfolioID

        return InvestmentPurchaseResult(
            transaction: transaction,
            holding: holding,
            banditFeeGBP: feeGBP,
            totalCostGBP: totalCostGBP
        )
    }
}
