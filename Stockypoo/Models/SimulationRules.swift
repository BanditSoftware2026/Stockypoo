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
    static let defaultCapitalGainsTaxRate: Decimal = Decimal(string: "0.24")!
    static let defaultDividendTaxRate: Decimal = Decimal(string: "0.3575")!
    static let defaultDividendAllowanceGBP: Decimal = 500
    private static let flatRateRulesVersion = "2.0"

    static func seedDefaultsIfNeeded(in context: NSManagedObjectContext) throws {
        try context.performAndWait {
            var changed = try migrateLegacyTaxYearDates(in: context)
            let historicalDefaultsAdded = try HistoricalTaxYearDefaultsSeeder.seedMissingDefaults(in: context)
            changed = changed || historicalDefaultsAdded
            let migratedBands = try migrateLegacyTaxBands(in: context)
            changed = changed || migratedBands

            let taxYearRequest: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
            taxYearRequest.fetchLimit = 1
            taxYearRequest.predicate = NSPredicate(format: "taxYear == %@", initialTaxYear)

            if try context.fetch(taxYearRequest).first == nil {
                _ = TaxYearRules(
                    context: context,
                    taxYear: initialTaxYear,
                    startDate: ukTaxYearDate(year: 2026, month: 4, day: 6),
                    endDate: ukTaxYearDate(year: 2027, month: 4, day: 5),
                    annualCGTExemptionGBP: 3000,
                    capitalGainsTaxRate: defaultCapitalGainsTaxRate,
                    dividendTaxRate: defaultDividendTaxRate,
                    dividendAllowanceGBP: defaultDividendAllowanceGBP
                )
                changed = true
            }

            let settingsRequest: NSFetchRequest<SimulationSettings> = SimulationSettings.fetchRequest()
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

    /// Moves dates seeded by the earlier UTC-midnight implementation to
    /// midnight in the UK timezone. Exact matching prevents changing custom dates.
    private static func migrateLegacyTaxYearDates(
        in context: NSManagedObjectContext
    ) throws -> Bool {
        let request: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
        let allRules = try context.fetch(request)
        var changed = false

        for rules in allRules {
            guard let taxYear = rules.taxYear,
                  let startYear = Int(taxYear.prefix(4)),
                  let storedStart = rules.startDate,
                  let storedEnd = rules.endDate else {
                continue
            }

            let legacyStart = date(
                year: startYear,
                month: 4,
                day: 6,
                timeZone: TimeZone(secondsFromGMT: 0)!
            )
            let legacyEnd = date(
                year: startYear + 1,
                month: 4,
                day: 5,
                timeZone: TimeZone(secondsFromGMT: 0)!
            )

            guard storedStart == legacyStart, storedEnd == legacyEnd else {
                continue
            }

            rules.startDate = ukTaxYearDate(year: startYear, month: 4, day: 6)
            rules.endDate = ukTaxYearDate(year: startYear + 1, month: 4, day: 5)
            rules.updatedAt = Date()
            changed = true
        }

        return changed
    }

    /// Copies the lowest-threshold legacy rate for each tax type into the
    /// corresponding flat-rate field, then removes the obsolete band rows.
    /// A zero allowance is migrated only on pre-2.0 records; zero is a valid
    /// user-configured value on current flat-rate records.
    private static func migrateLegacyTaxBands(
        in context: NSManagedObjectContext
    ) throws -> Bool {
        let rulesRequest: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
        let allRules = try context.fetch(rulesRequest)
        var changed = false

        for rules in allRules {
            var rulesChanged = false
            let isLegacy = isLegacyRulesVersion(rules.rulesVersion)

            let bandRequest: NSFetchRequest<TaxBand> = TaxBand.fetchRequest()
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
            let storedDividendAllowance = rules.dividendAllowanceGBP?.decimalValue
            let needsAllowanceMigration = storedDividendAllowance == nil
                || storedDividendAllowance == Decimal.zero
            if isLegacy && needsAllowanceMigration && expectedDividendAllowance > .zero {
                rules.dividendAllowanceGBP = NSDecimalNumber(decimal: expectedDividendAllowance)
                changed = true
                rulesChanged = true
            }

            for band in bands {
                context.delete(band)
                changed = true
                rulesChanged = true
            }

            // Mark every pre-2.0 row as migrated, even when it had no bands
            // and all of its flat-rate fields were already populated.
            if isLegacy {
                rules.rulesVersion = flatRateRulesVersion
                rulesChanged = true
            }

            if rulesChanged {
                rules.updatedAt = Date()
                changed = true
            }
        }

        return changed
    }

    private static func isLegacyRulesVersion(_ version: String?) -> Bool {
        guard let version, !version.isEmpty else { return true }
        guard let majorVersion = Int(version.split(separator: ".").first ?? "") else {
            return true
        }
        return majorVersion < 2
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

    private static func ukTaxYearDate(year: Int, month: Int, day: Int) -> Date {
        date(
            year: year,
            month: month,
            day: day,
            timeZone: TimeZone(identifier: "Europe/London")!
        )
    }

    private static func date(
        year: Int,
        month: Int,
        day: Int,
        timeZone: TimeZone
    ) -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = timeZone
        components.year = year
        components.month = month
        components.day = day
        return components.date!
    }
}

extension SimulationSettings {

    /// Reads the configured rate on the context's queue. A missing settings
    /// row uses the simulation fallback; fetch failures are allowed to throw.
    static func commissionRate(
        for tradeType: TradeType,
        in context: NSManagedObjectContext
    ) throws -> Decimal {
        try context.performAndWait {
            let request: NSFetchRequest<SimulationSettings> = SimulationSettings.fetchRequest()
            request.fetchLimit = 1
            request.predicate = NSPredicate(format: "settingsKey == %@", "default")

            guard let settings = try context.fetch(request).first else {
                return Decimal(string: "0.005")!
            }

            let storedRate = tradeType == .buy
                ? settings.buyCommissionRate
                : settings.sellCommissionRate
            return storedRate?.decimalValue ?? Decimal(string: "0.005")!
        }
    }
}
