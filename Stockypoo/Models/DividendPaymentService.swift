import Foundation
import CoreData

enum DividendPaymentError: Error, LocalizedError, Equatable {
    case invalidPaymentDate
    case paymentDateNotReached
    case invalidCalculation
    case alreadyProcessed

    var errorDescription: String? {
        switch self {
        case .invalidPaymentDate:
            return "The dividend does not have a payment date."
        case .paymentDateNotReached:
            return "The dividend payment date has not yet been reached."
        case .invalidCalculation:
            return "The dividend calculation does not match this portfolio or contains invalid amounts."
        case .alreadyProcessed:
            return "This dividend has already been paid into this portfolio."
        }
    }
}

struct DividendPaymentResult {
    let dividendRecord: DividendRecord
    let taxTransaction: TaxTransaction
}

/// Posts a calculated dividend to a simulated portfolio.
/// Call on the managed-object context's queue. The caller is responsible for saving.
struct DividendPaymentService {

    func process(
        _ calculation: DividendCalculation,
        for portfolio: Portfolio,
        stock: Stock,
        processingDate: Date = Date(),
        taxRulesVersion: String? = nil,
        in context: NSManagedObjectContext
    ) throws -> DividendPaymentResult {

        guard let portfolioID = portfolio.id,
              let stockID = stock.id,
              portfolioID == calculation.portfolioID,
              stockID == calculation.stockID,
              calculation.sharesHeld > .zero,
              calculation.grossAmountGBP >= .zero,
              calculation.withholdingTaxGBP >= .zero,
              calculation.estimatedDividendTaxGBP >= .zero,
              calculation.netAmountGBP >= .zero,
              calculation.netAmountGBP
                == calculation.grossAmountGBP
                    - calculation.withholdingTaxGBP
                    - calculation.estimatedDividendTaxGBP else {
            throw DividendPaymentError.invalidCalculation
        }

        guard let paymentDate = calculation.paymentDate else {
            throw DividendPaymentError.invalidPaymentDate
        }

        guard paymentDate <= processingDate else {
            throw DividendPaymentError.paymentDateNotReached
        }

        let duplicateRequest = NSFetchRequest<DividendRecord>(entityName: "DividendRecord")
        duplicateRequest.fetchLimit = 1
        duplicateRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND dividendEventID == %@",
            portfolio,
            calculation.dividendEventID as NSUUID
        )

        guard try context.fetch(duplicateRequest).isEmpty else {
            throw DividendPaymentError.alreadyProcessed
        }

        let record = DividendRecord(
            context: context,
            portfolio: portfolio,
            stock: stock,
            dividendEventID: calculation.dividendEventID,
            sharesHeld: calculation.sharesHeld,
            grossAmountGBP: calculation.grossAmountGBP,
            withholdingTaxGBP: calculation.withholdingTaxGBP,
            estimatedDividendTaxGBP: calculation.estimatedDividendTaxGBP,
            paymentDate: paymentDate
        )

        let taxYear = ukTaxYear(for: paymentDate)
        let rulesRequest = NSFetchRequest<TaxYearRules>(entityName: "TaxYearRules")
        rulesRequest.fetchLimit = 1
        rulesRequest.predicate = NSPredicate(format: "taxYear == %@", taxYear)
        let storedRules = try context.fetch(rulesRequest).first
        let resolvedRulesVersion = taxRulesVersion
            ?? storedRules?.rulesVersion
            ?? "simulation-v1"

        let taxTransaction = TaxTransaction(
            context: context,
            portfolio: portfolio,
            eventType: .dividend,
            taxableAmountGBP: calculation.taxableDividendAmountGBP,
            estimatedTaxGBP: calculation.estimatedDividendTaxGBP,
            taxYear: taxYear,
            taxRulesVersion: resolvedRulesVersion,
            dividendRecordID: record.id
        )

        let currentCash = (portfolio.cashBalanceGBP ?? .zero).decimalValue
        portfolio.cashBalanceGBP = NSDecimalNumber(
            decimal: currentCash + calculation.netAmountGBP
        )

        return DividendPaymentResult(
            dividendRecord: record,
            taxTransaction: taxTransaction
        )
    }

    private func ukTaxYear(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!

        let year = calendar.component(.year, from: date)
        let startOfTaxYear = calendar.date(
            from: DateComponents(year: year, month: 4, day: 6)
        )!
        let startYear = date >= startOfTaxYear ? year : year - 1
        let endYear = (startYear + 1) % 100

        return String(format: "%d/%02d", startYear, endYear)
    }
}
