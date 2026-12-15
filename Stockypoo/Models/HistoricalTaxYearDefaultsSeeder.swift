import CoreData
import Foundation

/// HMRC historical defaults for the simulator's higher-rate investor profile.
/// Existing rows are deliberately left untouched so user customisations survive.
enum HistoricalTaxYearDefaultsSeeder {

    private struct Defaults {
        let startYear: Int
        let cgtExemption: Decimal
        let cgtRate: Decimal
        let dividendAllowance: Decimal
        let dividendRate: Decimal
    }

    private static let defaults: [Defaults] = [
        .init(startYear: 2016, cgtExemption: 11_100, cgtRate: 0.20, dividendAllowance: 5_000, dividendRate: 0.325),
        .init(startYear: 2017, cgtExemption: 11_300, cgtRate: 0.20, dividendAllowance: 5_000, dividendRate: 0.325),
        .init(startYear: 2018, cgtExemption: 11_700, cgtRate: 0.20, dividendAllowance: 2_000, dividendRate: 0.325),
        .init(startYear: 2019, cgtExemption: 12_000, cgtRate: 0.20, dividendAllowance: 2_000, dividendRate: 0.325),
        .init(startYear: 2020, cgtExemption: 12_300, cgtRate: 0.20, dividendAllowance: 2_000, dividendRate: 0.325),
        .init(startYear: 2021, cgtExemption: 12_300, cgtRate: 0.20, dividendAllowance: 2_000, dividendRate: 0.325),
        .init(startYear: 2022, cgtExemption: 12_300, cgtRate: 0.20, dividendAllowance: 2_000, dividendRate: 0.3375),
        .init(startYear: 2023, cgtExemption: 6_000, cgtRate: 0.20, dividendAllowance: 1_000, dividendRate: 0.3375),
        .init(startYear: 2024, cgtExemption: 3_000, cgtRate: 0.24, dividendAllowance: 500, dividendRate: 0.3375),
        .init(startYear: 2025, cgtExemption: 3_000, cgtRate: 0.24, dividendAllowance: 500, dividendRate: 0.3375),
        .init(startYear: 2026, cgtExemption: 3_000, cgtRate: 0.24, dividendAllowance: 500, dividendRate: 0.3575)
    ]

    static func seedMissingDefaults(in context: NSManagedObjectContext) throws -> Bool {
        var changed = false
        for item in defaults {
            let taxYear = String(format: "%d/%02d", item.startYear, (item.startYear + 1) % 100)
            let request = NSFetchRequest<TaxYearRules>(entityName: "TaxYearRules")
            request.fetchLimit = 1
            request.predicate = NSPredicate(format: "taxYear == %@", taxYear)
            guard try context.fetch(request).first == nil else { continue }

            _ = TaxYearRules(
                context: context,
                taxYear: taxYear,
                startDate: taxYearDate(year: item.startYear, month: 4, day: 6),
                endDate: taxYearDate(year: item.startYear + 1, month: 4, day: 5),
                annualCGTExemptionGBP: item.cgtExemption,
                capitalGainsTaxRate: item.cgtRate,
                dividendTaxRate: item.dividendRate,
                dividendAllowanceGBP: item.dividendAllowance,
                rulesVersion: "3.0-hmrc-higher-rate"
            )
            changed = true
        }
        return changed
    }

    private static func taxYearDate(year: Int, month: Int, day: Int) -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(identifier: "Europe/London")
        components.year = year
        components.month = month
        components.day = day
        return components.date!
    }
}
