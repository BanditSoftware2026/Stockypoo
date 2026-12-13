import CoreData
import Foundation

/// Tax categories retained only to migrate existing V3 TaxBand records.
enum SimulationTaxType: String {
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
        capitalGainsTaxRate: Decimal,
        dividendTaxRate: Decimal,
        dividendAllowanceGBP: Decimal = 500,
        rulesVersion: String = "2.0"
    ) {
        self.init(context: context)
        id = UUID()
        self.taxYear = taxYear
        self.startDate = startDate
        self.endDate = endDate
        self.annualCGTExemptionGBP = NSDecimalNumber(decimal: annualCGTExemptionGBP)
        self.capitalGainsTaxRate = NSDecimalNumber(decimal: capitalGainsTaxRate)
        self.dividendTaxRate = NSDecimalNumber(decimal: dividendTaxRate)
        self.dividendAllowanceGBP = NSDecimalNumber(decimal: dividendAllowanceGBP)
        self.rulesVersion = rulesVersion
        createdAt = Date()
        updatedAt = Date()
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

/// Creates initial rules and upgrades legacy V3 band records exactly once.
/// Existing user-edited rates are carried into the flat-rate fields.
enum SimulationRulesSeeder {

    static let initialTaxYear = "2026/27"
    static let defaultCapitalGainsTaxRate: Decimal = Decimal(string: "0.40")!
    static let defaultDividendTaxRate: Decimal = .zero
    static let defaultDividendAllowanceGBP: Decimal = 500

    static func seedDefaultsIfNeeded(in context: NSManagedObjectContext) throws {
        try context.performAndWait {
            var changed = try migrateLegacyTaxBands(in: context)

            let taxYearRequest = NSFetchRequest<TaxYearRules>(entityName: "TaxYearRules")
            taxYearRequest.fetchLimit = 1
            taxYearRequest.predicate = NSPredicate(format: "taxYear == %@", initialTaxYear)

            if try context.fetch(taxYearRequest).first == nil {
                _ = TaxYearRules(
                    context: context,
                    taxYear: initialTaxYear,
                    startDate: utcDate(year: 2026, month: 4, day: 6),
                    endDate: utcDate(year: 2027, month: 4, day: 5),
                    annualCGTExemptionGBP: 5000,
                    capitalGainsTaxRate: defaultCapitalGainsTaxRate,
                    dividendTaxRate: defaultDividendTaxRate,
                    dividendAllowanceGBP: defaultDividendAllowanceGBP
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
        }
    }

    /// Copies the lowest-threshold legacy rate for each tax type into the
    /// corresponding flat-rate field, then removes the obsolete band rows.
    private static func migrateLegacyTaxBands(
        in context: NSManagedObjectContext
    ) throws -> Bool {
        let rulesRequest = NSFetchRequest<TaxYearRules>(entityName: "TaxYearRules")
        let allRules = try context.fetch(rulesRequest)
        var changed = false

        for rules in allRules {
            var rulesChanged = false
            let bandRequest = NSFetchRequest<TaxBand>(entityName: "TaxBand")
            bandRequest.predicate = NSPredicate(format: "taxYearRules == %@", rules)
            let bands = try context.fetch(bandRequest)

            if rules.capitalGainsTaxRate == nil {
                let legacyRate = bands
                    .filter { $0.taxTypeRawValue == SimulationTaxType.capitalGains.rawValue }
                    .sorted {
                        let left = ($0.lowerThresholdGBP ?? .zero).decimalValue
                        let right = ($1.lowerThresholdGBP ?? .zero).decimalValue
                        if left != right { return left < right }
                        return $0.sortOrder < $1.sortOrder
                    }
                    .first?.rate?.decimalValue

                rules.capitalGainsTaxRate = NSDecimalNumber(
                    decimal: legacyRate ?? defaultCapitalGainsTaxRate
                )
                changed = true
                rulesChanged = true
            }

            if rules.dividendTaxRate == nil {
                let legacyRate = bands
                    .filter { $0.taxTypeRawValue == SimulationTaxType.dividend.rawValue }
                    .sorted {
                        let left = ($0.lowerThresholdGBP ?? .zero).decimalValue
                        let right = ($1.lowerThresholdGBP ?? .zero).decimalValue
                        if left != right { return left < right }
                        return $0.sortOrder < $1.sortOrder
                    }
                    .first?.rate?.decimalValue

                rules.dividendTaxRate = NSDecimalNumber(
                    decimal: legacyRate ?? defaultDividendTaxRate
                )
                changed = true
                rulesChanged = true
            }

            let expectedDividendAllowance = defaultDividendAllowance(for: rules.taxYear ?? "")
            if (rules.dividendAllowanceGBP ?? .zero).decimalValue == .zero,
               expectedDividendAllowance > .zero {
                rules.dividendAllowanceGBP = NSDecimalNumber(decimal: expectedDividendAllowance)
                changed = true
                rulesChanged = true
            }

            for band in bands {
                context.delete(band)
                changed = true
                rulesChanged = true
            }

            if rulesChanged {
                rules.rulesVersion = "2.0"
                rules.updatedAt = Date()
            }
        }

        return changed
    }

    private static func defaultDividendAllowance(for taxYear: String) -> Decimal {
        let startYear = Int(taxYear.prefix(4)) ?? 0
        switch startYear {
        case 2024...:
            return 500
        case 2023:
            return 1000
        case 2022:
            return 2000
        default:
            return .zero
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

extension SimulationSettings {
    static func commissionRate(for tradeType: TradeType, in context: NSManagedObjectContext) -> Decimal {
        let request = NSFetchRequest<SimulationSettings>(entityName: "SimulationSettings")
        request.fetchLimit = 1
        request.predicate = NSPredicate(format: "settingsKey == %@", "default")
        guard let settings = try? context.fetch(request).first else {
            return Decimal(string: "0.005")!
        }
        let storedRate = tradeType == .buy
            ? settings.buyCommissionRate
            : settings.sellCommissionRate
        return storedRate?.decimalValue ?? Decimal(string: "0.005")!
    }
}
