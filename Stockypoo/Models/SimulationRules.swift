import CoreData
import Foundation

/// Identifies which progressive tax schedule a band belongs to.
enum SimulationTaxType: String, CaseIterable {
    case capitalGains
    case dividend
}

extension TaxYearRules {

    convenience init(
        context: NSManagedObjectContext,
        taxYear: String,
        startDate: Date,
        endDate: Date,
        annualCGTExemptionGBP: Decimal,
        dividendAllowanceGBP: Decimal,
        rulesVersion: String = "1.0"
    ) {
        self.init(context: context)
        id = UUID()
        self.taxYear = taxYear
        self.startDate = startDate
        self.endDate = endDate
        self.annualCGTExemptionGBP = NSDecimalNumber(decimal: annualCGTExemptionGBP)
        self.dividendAllowanceGBP = NSDecimalNumber(decimal: dividendAllowanceGBP)
        self.rulesVersion = rulesVersion
        createdAt = Date()
        updatedAt = Date()
    }
}

extension TaxBand {

    convenience init(
        context: NSManagedObjectContext,
        taxYearRules: TaxYearRules,
        taxType: SimulationTaxType,
        lowerThresholdGBP: Decimal,
        upperThresholdGBP: Decimal? = nil,
        rate: Decimal,
        sortOrder: Int32 = 0
    ) {
        self.init(context: context)
        id = UUID()
        self.taxYearRules = taxYearRules
        taxTypeRawValue = taxType.rawValue
        self.lowerThresholdGBP = NSDecimalNumber(decimal: lowerThresholdGBP)
        self.upperThresholdGBP = upperThresholdGBP.map { NSDecimalNumber(decimal: $0) }
        self.rate = NSDecimalNumber(decimal: rate)
        self.sortOrder = sortOrder
    }

    var taxType: SimulationTaxType? {
        guard let taxTypeRawValue else { return nil }
        return SimulationTaxType(rawValue: taxTypeRawValue)
    }
}

extension SimulationSettings {

    convenience init(
        context: NSManagedObjectContext,
        buyCommissionRate: Decimal = Decimal(string: "0.005")!,
        sellCommissionRate: Decimal = Decimal(string: "0.005")!
    ) {
        self.init(context: context)
        id = UUID()
        settingsKey = "default"
        self.buyCommissionRate = NSDecimalNumber(decimal: buyCommissionRate)
        self.sellCommissionRate = NSDecimalNumber(decimal: sellCommissionRate)
        createdAt = Date()
        updatedAt = Date()
    }
}

/// Creates the initial rules once. Existing user-edited values are never overwritten.
enum SimulationRulesSeeder {

    static let initialTaxYear = "2026/27"

    static func seedDefaultsIfNeeded(in context: NSManagedObjectContext) throws {
        try context.performAndWait {
            let taxYearRequest = NSFetchRequest<TaxYearRules>(entityName: "TaxYearRules")
            taxYearRequest.fetchLimit = 1
            taxYearRequest.predicate = NSPredicate(format: "taxYear == %@", initialTaxYear)

            var changed = false

            let rules: TaxYearRules
            if let existing = try context.fetch(taxYearRequest).first {
                rules = existing
            } else {
                rules = TaxYearRules(
                    context: context,
                    taxYear: initialTaxYear,
                    startDate: utcDate(year: 2026, month: 4, day: 6),
                    endDate: utcDate(year: 2027, month: 4, day: 5),
                    annualCGTExemptionGBP: 5000,
                    dividendAllowanceGBP: 0
                )

                _ = TaxBand(
                    context: context,
                    taxYearRules: rules,
                    taxType: .capitalGains,
                    lowerThresholdGBP: 0,
                    rate: Decimal(string: "0.40")!
                )
                _ = TaxBand(
                    context: context,
                    taxYearRules: rules,
                    taxType: .dividend,
                    lowerThresholdGBP: 0,
                    rate: 0
                )
                changed = true
            }

            let settingsRequest = NSFetchRequest<SimulationSettings>(entityName: "SimulationSettings")
            settingsRequest.fetchLimit = 1
            settingsRequest.predicate = NSPredicate(format: "settingsKey == %@", "default")

            if try context.fetch(settingsRequest).first == nil {
                _ = SimulationSettings(
                    context: context,
                    buyCommissionRate: Decimal(string: "0.005")!,
                    sellCommissionRate: Decimal(string: "0.005")!
                )
                changed = true
            }

            if changed {
                try context.save()
            }

            _ = rules
        }
    }

    private static func utcDate(year: Int, month: Int, day: Int) -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day
        return components.date!
    }
}
