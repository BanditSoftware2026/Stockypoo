import Foundation
import CoreData

enum DividendCalculationError: Error, LocalizedError, Equatable {
    case missingDividendDetails
    case invalidTradeQuantity
    case invalidTradeHistory
    case invalidTaxRate
    case combinedTaxRatesExceedOne

    var errorDescription: String? {
        switch self {
        case .missingDividendDetails:
            return "The dividend event is missing required details."
        case .invalidTradeQuantity:
            return "A completed trade has an invalid quantity."
        case .invalidTradeHistory:
            return "The investment share history contains an invalid transaction or stock split."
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
    let taxableDividendAmountGBP: Decimal
    let estimatedDividendTaxGBP: Decimal
    let netAmountGBP: Decimal

    /// Deducts a treaty-rate estimate and credits it against UK dividend tax.
    /// A calculation that already has withholding is returned unchanged.
    func deductingEstimatedWithholding(_ amountGBP: Decimal) -> DividendCalculation {
        guard withholdingTaxGBP == .zero else { return self }

        let ukTax = DividendForeignTaxCredit.ukTax(
            beforeCredit: estimatedDividendTaxGBP,
            withheld: amountGBP,
            treatyAmount: amountGBP
        )

        return DividendCalculation(
            portfolioID: portfolioID,
            stockID: stockID,
            dividendEventID: dividendEventID,
            exDate: exDate,
            paymentDate: paymentDate,
            currencyCode: currencyCode,
            amountPerShare: amountPerShare,
            sharesHeld: sharesHeld,
            grossAmount: grossAmount,
            exchangeRateToGBP: exchangeRateToGBP,
            grossAmountGBP: grossAmountGBP,
            withholdingTaxGBP: amountGBP,
            taxableDividendAmountGBP: taxableDividendAmountGBP,
            estimatedDividendTaxGBP: ukTax,
            netAmountGBP: grossAmountGBP - amountGBP - ukTax
        )
    }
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
        withholdingTaxRate: Decimal = 0,
        estimatedDividendTaxRate: Decimal? = nil,
        paymentDate: Date? = nil,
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

        guard (0...1).contains(withholdingTaxRate) else {
            throw DividendCalculationError.invalidTaxRate
        }

        let resolvedPaymentDate = paymentDate ?? event.paymentDate
        let conversionDate = resolvedPaymentDate ?? exDate
        let taxYear = ukTaxYear(for: conversionDate)
        let rulesRequest: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
        rulesRequest.fetchLimit = 1
        rulesRequest.predicate = NSPredicate(format: "taxYear == %@", taxYear)
        let storedRules = try context.fetch(rulesRequest).first
        let resolvedDividendTaxRate = estimatedDividendTaxRate
            ?? storedRules?.dividendTaxRate?.decimalValue
            ?? .zero

        guard (0...1).contains(resolvedDividendTaxRate) else {
            throw DividendCalculationError.invalidTaxRate
        }

        guard withholdingTaxRate + resolvedDividendTaxRate <= 1 else {
            throw DividendCalculationError.combinedTaxRatesExceedOne
        }
        // London-listed shares are quoted in pence (GBX/GBp). Dividend
        // amounts supplied in that currency convert directly at 100 pence/GBP.
        let exchangeRateToGBP: Decimal
        if MarketDataCurrencyCode.isPence(currencyCode) {
            exchangeRateToGBP = Decimal(string: "0.01")!
        } else {
            exchangeRateToGBP = try ExchangeRateLookupService().rate(
                from: currencyCode,
                to: CurrencyCode.gbp,
                on: conversionDate,
                in: context
            )
        }

        let sharesHeld: Decimal
        do {
            sharesHeld = try InvestmentShareHistory().sharesHeld(
                by: portfolio,
                in: stock,
                before: exDate,
                in: context
            )
        } catch InvestmentShareHistoryError.invalidTradeType {
            throw DividendCalculationError.invalidTradeHistory
        } catch {
            throw DividendCalculationError.invalidTradeQuantity
        }

        let amountPerShare = (event.amountPerShare ?? .zero).decimalValue
        let grossAmount = sharesHeld * amountPerShare
        let grossAmountGBP = grossAmount * exchangeRateToGBP
        let withholdingTaxGBP = grossAmountGBP * withholdingTaxRate

        let dividendAllowanceGBP = storedRules?.dividendAllowanceGBP?.decimalValue ?? 500
        let priorDividendsRequest: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
        // The dividend allowance is taxpayer-level and shared across
        // portfolios. Filter in memory so pending, unsaved records in the
        // current context are included consistently by Core Data.
        priorDividendsRequest.includesPendingChanges = true
        let taxYearStartDate = taxYearStart(for: conversionDate)
        let priorGrossDividendsGBP = try context.fetch(priorDividendsRequest).reduce(Decimal.zero) {
            guard let paymentDate = $1.paymentDate,
                  paymentDate >= taxYearStartDate,
                  paymentDate <= conversionDate else {
                return $0
            }
            return $0 + (($1.grossAmountGBP ?? .zero).decimalValue)
        }
        let remainingAllowanceGBP = max(.zero, dividendAllowanceGBP - priorGrossDividendsGBP)
        let taxableDividendGBP = max(.zero, grossAmountGBP - remainingAllowanceGBP)
        let estimatedDividendTaxGBP = taxableDividendGBP * resolvedDividendTaxRate
        let netAmountGBP = grossAmountGBP
            - withholdingTaxGBP
            - estimatedDividendTaxGBP

        return DividendCalculation(
            portfolioID: portfolioID,
            stockID: stockID,
            dividendEventID: eventID,
            exDate: exDate,
            paymentDate: resolvedPaymentDate,
            currencyCode: currencyCode.uppercased(),
            amountPerShare: amountPerShare,
            sharesHeld: sharesHeld,
            grossAmount: grossAmount,
            exchangeRateToGBP: exchangeRateToGBP,
            grossAmountGBP: grossAmountGBP,
            withholdingTaxGBP: withholdingTaxGBP,
            taxableDividendAmountGBP: taxableDividendGBP,
            estimatedDividendTaxGBP: estimatedDividendTaxGBP,
            netAmountGBP: netAmountGBP
        )
    }

    private func taxYearStart(for date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let year = calendar.component(.year, from: date)
        let startThisYear = calendar.date(from: DateComponents(year: year, month: 4, day: 6))!
        let startYear = date >= startThisYear ? year : year - 1
        return calendar.date(from: DateComponents(year: startYear, month: 4, day: 6))!
    }

    private func ukTaxYear(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let year = calendar.component(.year, from: date)
        let start = calendar.date(from: DateComponents(year: year, month: 4, day: 6))!
        let startYear = date >= start ? year : year - 1
        return String(format: "%d/%02d", startYear, (startYear + 1) % 100)
    }
}
