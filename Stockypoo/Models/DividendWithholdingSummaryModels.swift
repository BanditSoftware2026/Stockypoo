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
