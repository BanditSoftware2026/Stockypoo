import Foundation

/// Display-only totals of the estimates stored on dividend records.
struct DividendWithholdingSummary: Equatable {
    struct Item {
        let estimateGBP: Decimal?
        let paymentDate: Date?
        let datasetVersion: String?
    }

    let totalGBP: Decimal
    let estimatedCount: Int
    let dividendCount: Int
    /// Estimates for dividends paid before the rates used were published.
    let backfilledCount: Int

    init(items: [Item]) {
        let estimated = items.filter { $0.estimateGBP != nil }
        totalGBP = estimated.reduce(.zero) { $0 + ($1.estimateGBP ?? .zero) }
        estimatedCount = estimated.count
        dividendCount = items.count

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        backfilledCount = estimated.filter { item in
            guard let paid = item.paymentDate,
                  let version = item.datasetVersion,
                  let published = formatter.date(from: version) else {
                return false
            }
            return paid < published
        }.count
    }
}

/// Wording for the withholding line on one recorded dividend.
struct DividendWithholdingRowText {
    /// Returns nil when no estimate applies: a UK stock or a deduction that
    /// differs from the estimate. A deducted estimate is marked as such.
    static func estimate(
        countryCode: String?,
        actualGBP: Decimal,
        item: DividendWithholdingSummary.Item,
        rate: Decimal?
    ) -> String? {
        guard countryCode?.uppercased() != "GB",
              actualGBP == .zero || actualGBP == item.estimateGBP else { return nil }
        guard let amount = item.estimateGBP, let rate else {
            return "Treaty-rate estimate unavailable"
        }
        let backfilled = DividendWithholdingSummary(items: [item]).backfilledCount > 0
        return "Treaty-rate estimate \(amount.formatted(.currency(code: CurrencyCode.gbp))) "
            + "(\(rate.formatted(.percent)))"
            + (actualGBP > .zero ? " · deducted" : "")
            + (backfilled ? " · backfilled" : "")
    }
}

/// Credit for simulated foreign withholding against estimated UK dividend tax.
enum DividendForeignTaxCredit {

    /// The credit never exceeds the amount withheld, the treaty-rate amount
    /// or the UK tax on the same dividend. Without a treaty amount there is none.
    static func ukTax(
        beforeCredit: Decimal,
        withheld: Decimal,
        treatyAmount: Decimal?
    ) -> Decimal {
        let credit = max(.zero, min(withheld, treatyAmount ?? .zero))
        return max(.zero, beforeCredit - credit)
    }
}
