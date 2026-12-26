import Foundation
import CoreData

/// Adds treaty-rate estimates to dividends recorded without one.
///
/// Only the estimate fields are written. Cash, tax and existing estimates are
/// never changed.
struct DividendWithholdingBackfillService {

    /// True when a foreign dividend still has no estimate.
    func hasCandidates(in context: NSManagedObjectContext) throws -> Bool {
        try candidates(in: context).isEmpty == false
    }

    /// Returns the number of records given an estimate. The caller saves.
    @discardableResult
    func backfill(
        in context: NSManagedObjectContext,
        using dataset: DividendWithholdingRateDataset
    ) throws -> Int {
        var updatedCount = 0

        for record in try candidates(in: context) {
            // Without the event we cannot tell whether it was a special dividend.
            guard let eventID = record.dividendEventID,
                  let gross = record.grossAmountGBP?.decimalValue else {
                continue
            }
            let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
            request.fetchLimit = 1
            request.predicate = NSPredicate(format: "id == %@", eventID as NSUUID)
            guard let event = try context.fetch(request).first else { continue }

            let type = (event.value(forKey: "dividendType") as? String) ?? ""
            // The rate is proportional, so the stored GBP gross gives a GBP estimate.
            let result = DividendWithholdingCalculator().calculate(
                DividendWithholdingInput(
                    countryCode: record.stock?.countryCode,
                    grossAmount: gross,
                    actualWithholding: nil,
                    frankedFraction: nil,
                    isSpecialDistribution: type.localizedCaseInsensitiveContains("special"),
                    isKnownADR: false,
                    paymentDate: record.paymentDate
                ),
                using: dataset
            )
            guard case .estimate(let estimate) = result else { continue }

            record.withholdingEstimateRate = NSDecimalNumber(decimal: estimate.rate)
            record.withholdingEstimateAmountGBP = NSDecimalNumber(decimal: estimate.amount)
            record.withholdingEstimateCountryCode = estimate.countryCode
            record.withholdingEstimateDatasetVersion = estimate.datasetVersion
            updatedCount += 1
        }

        return updatedCount
    }

    private func candidates(in context: NSManagedObjectContext) throws -> [DividendRecord] {
        let request: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
        request.predicate = NSPredicate(format: "withholdingEstimateAmountGBP == nil")
        return try context.fetch(request).filter { record in
            let country = (record.stock?.countryCode ?? "").uppercased()
            let actual = record.withholdingTaxGBP?.decimalValue ?? .zero
            return !country.isEmpty && country != "GB" && actual == .zero
        }
    }
}
