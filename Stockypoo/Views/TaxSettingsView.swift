import SwiftUI
import CoreData

@MainActor
struct TaxSettingsView: View {
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "startDate", ascending: true)],
        animation: .default
    ) private var taxYears: FetchedResults<TaxYearRules>

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: true)],
        predicate: NSPredicate(format: "settingsKey == %@", "default"),
        animation: .default
    ) private var simulationSettings: FetchedResults<SimulationSettings>

    @State private var selectedTaxYear: String?
    @State private var exemptionText = ""
    @State private var capitalGainsRateText = ""
    @State private var dividendRateText = ""
    @State private var dividendAllowanceText = ""
    @State private var buyCommissionText = ""
    @State private var sellCommissionText = ""
    @State private var errorMessage: String?
    @State private var showingSaved = false

    private var selectedRules: TaxYearRules? {
        taxYears.first { $0.taxYear == selectedTaxYear }
    }

    private var settings: SimulationSettings? {
        simulationSettings.first
    }

    var body: some View {
        Form {
            Section {
                Text("These are simplified Stockypoo simulation assumptions, not HMRC tax bands or a real-world tax calculation. The flat rates are intentionally configurable.")
                    .font(.footnote)
                    .foregroundColor(.secondary)

                if taxYears.isEmpty {
                    Text("No tax years have been configured.")
                        .foregroundColor(.secondary)
                } else {
                    Picker("Financial year", selection: $selectedTaxYear) {
                        ForEach(Array(taxYears.reversed()), id: \.objectID) { rules in
                            Text(rules.taxYear ?? "Unknown")
                                .tag(rules.taxYear as String?)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Annual CGT exemption")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        HStack {
                            Text("£")
                                .foregroundColor(.secondary)
                            TextField("Enter amount", text: $exemptionText)
                                .keyboardType(.decimalPad)
                                .accessibilityLabel("Annual capital gains tax exemption in pounds")
                        }
                    }
                    .padding(.vertical, 6)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Simulation capital gains tax rate")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        HStack {
                            TextField("Enter rate", text: $capitalGainsRateText)
                                .keyboardType(.decimalPad)
                                .accessibilityLabel("Capital gains tax rate")
                            Text("%")
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 6)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Simulation dividend tax rate")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        HStack {
                            TextField("Enter rate", text: $dividendRateText)
                                .keyboardType(.decimalPad)
                                .accessibilityLabel("Dividend tax rate")
                            Text("%")
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Annual dividend allowance")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        HStack {
                            Text("£")
                                .foregroundColor(.secondary)
                            TextField("Enter amount", text: $dividendAllowanceText)
                                .keyboardType(.decimalPad)
                                .accessibilityLabel("Annual dividend allowance in pounds")
                        }
                    }
                    .padding(.vertical, 6)
                    Text("The allowance is shared across all portfolios for this financial year.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Button {
                    addNextTaxYear()
                } label: {
                    Label("Add next financial year", systemImage: "plus")
                }
                .disabled(taxYears.isEmpty)
            } header: {
                Text("Annual tax rules")
            } footer: {
                Text("Each financial year has its own configurable simulation rates and CGT exemption. Changes recalculate tax on existing transactions in that year, across all portfolios. Adding a year copies the previous year's settings; review them before using the new year.")
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Buy commission")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    HStack {
                        TextField("Enter rate", text: $buyCommissionText)
                            .keyboardType(.decimalPad)
                            .accessibilityLabel("Bandit Bank buy commission rate")
                        Text("%")
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 6)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Sell commission")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    HStack {
                        TextField("Enter rate", text: $sellCommissionText)
                            .keyboardType(.decimalPad)
                            .accessibilityLabel("Bandit Bank sell commission rate")
                        Text("%")
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("Bandit Bank")
            } footer: {
                Text("These rates apply to new simulated purchases and sales. Fees already charged to completed trades are not changed.")
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }

            Section {
                Button("Save settings") {
                    saveSettings()
                }
                .fontWeight(.semibold)
                .disabled(selectedRules == nil || settings == nil)
            }

            ClearAllDataSection(onCleared: { dismiss() })
        }
        .navigationTitle("Tax & Bank Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
        }
        .onAppear(perform: loadFields)
        .onChange(of: selectedTaxYear) { _ in loadFields() }
        .alert("Settings saved", isPresented: $showingSaved) {
            Button("OK") { }
        } message: {
            Text("Settings have been saved. Tax deductions, portfolio cash and Tax Paid totals are recalculated whenever the selected financial-year tax rules change.")
        }
    }

    private func loadFields() {
        guard let rules = selectedRules ?? taxYears.last else { return }
        if selectedTaxYear == nil {
            selectedTaxYear = rules.taxYear
        }
        exemptionText = decimalText(rules.annualCGTExemptionGBP?.decimalValue ?? 5000)
        capitalGainsRateText = percentageText(rules.capitalGainsTaxRate?.decimalValue ?? 0.40)
        dividendRateText = percentageText(rules.dividendTaxRate?.decimalValue ?? 0)
        dividendAllowanceText = decimalText(rules.dividendAllowanceGBP?.decimalValue ?? 500)
        if let settings {
            buyCommissionText = percentageText(settings.buyCommissionRate?.decimalValue ?? 0.005)
            sellCommissionText = percentageText(settings.sellCommissionRate?.decimalValue ?? 0.005)
        }
    }

    private func saveSettings() {
        guard DataActivityCoordinator.shared.beginActivity() else {
            errorMessage = DataActivityCoordinator.clearingMessage
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        guard let rules = selectedRules,
              let settings,
              let exemption = decimal(exemptionText),
              let capitalRate = decimal(capitalGainsRateText),
              let dividendRate = decimal(dividendRateText),
              let dividendAllowance = decimal(dividendAllowanceText),
              let buyRate = decimal(buyCommissionText),
              let sellRate = decimal(sellCommissionText) else {
            errorMessage = "Enter valid numbers in every field."
            return
        }

        guard exemption >= .zero,
              capitalRate >= .zero && capitalRate <= 100,
              dividendRate >= .zero && dividendRate <= 100,
              dividendAllowance >= .zero,
              buyRate >= .zero && buyRate <= 100,
              sellRate >= .zero && sellRate <= 100 else {
            errorMessage = "The exemptions cannot be negative and each rate must be between 0% and 100%."
            return
        }

        let storedExemption = rules.annualCGTExemptionGBP?.decimalValue ?? .zero
        let storedCapitalRate = rules.capitalGainsTaxRate?.decimalValue ?? .zero
        let storedDividendRate = rules.dividendTaxRate?.decimalValue ?? .zero
        let storedDividendAllowance = rules.dividendAllowanceGBP?.decimalValue ?? .zero
        let newCapitalRate = capitalRate / 100
        let newDividendRate = dividendRate / 100
        let taxRulesChanged = storedExemption != exemption
            || storedCapitalRate != newCapitalRate
            || storedDividendRate != newDividendRate
            || storedDividendAllowance != dividendAllowance

        if taxRulesChanged {
            rules.annualCGTExemptionGBP = NSDecimalNumber(decimal: exemption)
            rules.capitalGainsTaxRate = NSDecimalNumber(decimal: newCapitalRate)
            rules.dividendTaxRate = NSDecimalNumber(decimal: newDividendRate)
            rules.dividendAllowanceGBP = NSDecimalNumber(decimal: dividendAllowance)
            rules.rulesVersion = "2.2"
            rules.updatedAt = Date()
        }

        settings.buyCommissionRate = NSDecimalNumber(decimal: buyRate / 100)
        settings.sellCommissionRate = NSDecimalNumber(decimal: sellRate / 100)
        settings.updatedAt = Date()

        do {
            if taxRulesChanged {
                try TaxYearRecalculationService().recalculate(rules, in: context)
            }
            try context.save()
            errorMessage = nil
            showingSaved = true
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
        }
    }

    private func addNextTaxYear() {
        guard let latest = taxYears.last,
              let oldStart = latest.startDate,
              let oldEnd = latest.endDate,
              let newStart = nextTaxYearDate(from: oldStart),
              let newEnd = nextTaxYearDate(from: oldEnd) else {
            errorMessage = "The next financial year could not be created."
            return
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let startYear = calendar.component(.year, from: newStart)
        let taxYear = String(format: "%d/%02d", startYear, (startYear + 1) % 100)

        guard !taxYears.contains(where: { $0.taxYear == taxYear }) else {
            errorMessage = "That financial year already exists."
            return
        }

        _ = TaxYearRules(
            context: context,
            taxYear: taxYear,
            startDate: newStart,
            endDate: newEnd,
            annualCGTExemptionGBP: latest.annualCGTExemptionGBP?.decimalValue ?? 5000,
            capitalGainsTaxRate: latest.capitalGainsTaxRate?.decimalValue ?? 0.40,
            dividendTaxRate: latest.dividendTaxRate?.decimalValue ?? 0,
            dividendAllowanceGBP: latest.dividendAllowanceGBP?.decimalValue ?? 500
        )

        do {
            try context.save()
            selectedTaxYear = taxYear
            loadFields()
            errorMessage = nil
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
        }
    }

    private func nextTaxYearDate(from date: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar.date(byAdding: .year, value: 1, to: date)
    }

    private func decimal(_ text: String) -> Decimal? {
        Decimal(
            string: text.trimmingCharacters(in: .whitespacesAndNewlines),
            locale: Locale(identifier: "en_GB")
        )
    }

    private func decimalText(_ value: Decimal) -> String {
        NSDecimalNumber(decimal: value).stringValue
    }

    private func percentageText(_ value: Decimal) -> String {
        NSDecimalNumber(decimal: value * 100).stringValue
    }
}

enum TaxYearRecalculationError: Error, LocalizedError {
    case dividendTaxesExceedGross

    var errorDescription: String? {
        "The selected dividend tax rate, combined with withholding tax, exceeds a dividend's gross amount. Reduce the rate before saving."
    }
}

/// Rebuilds the selected year's derived tax records from the transaction and
/// dividend ledgers, then refreshes every portfolio's Tax Paid total and cash history.
struct TaxYearRecalculationService {

    func recalculate(_ rules: TaxYearRules, in context: NSManagedObjectContext) throws {
        guard let taxYear = rules.taxYear,
              let startDate = rules.startDate,
              let endDate = rules.endDate else { return }

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(identifier: "Europe/London")!
        let exclusiveEnd = utcCalendar.date(
            byAdding: .day,
            value: 1,
            to: endDate
        ) ?? endDate.addingTimeInterval(86_400)

        let salesRequest: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
        salesRequest.predicate = NSPredicate(
            format: "statusRawValue == %@ AND tradeTypeRawValue == %@ AND executedAt >= %@ AND executedAt < %@",
            TransactionStatus.completed.rawValue,
            TradeType.sell.rawValue,
            startDate as NSDate,
            exclusiveEnd as NSDate
        )
        salesRequest.sortDescriptors = [NSSortDescriptor(key: "executedAt", ascending: true)]

        if let firstSale = try context.fetch(salesRequest).first,
           let portfolio = firstSale.portfolio,
           let stock = firstSale.stock,
           let executedAt = firstSale.executedAt {
            let history = try RealisedGainLossService().calculate(
                for: portfolio,
                stock: stock,
                in: context
            )
            _ = try RealisedGainLossProcessingService().process(
                history,
                for: portfolio,
                stock: stock,
                taxYearDate: executedAt,
                in: context
            )
        } else {
            let oldCGTRequest: NSFetchRequest<TaxTransaction> = TaxTransaction.fetchRequest()
            oldCGTRequest.predicate = NSPredicate(
                format: "taxYear == %@ AND eventTypeRawValue == %@",
                taxYear,
                TaxEventType.capitalGain.rawValue
            )
            for record in try context.fetch(oldCGTRequest) {
                context.delete(record)
            }
        }

        let dividendRate = rules.dividendTaxRate?.decimalValue ?? .zero
        let dividendAllowance = rules.dividendAllowanceGBP?.decimalValue ?? 500
        let dividendRequest: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
        dividendRequest.predicate = NSPredicate(
            format: "paymentDate >= %@ AND paymentDate < %@",
            startDate as NSDate,
            exclusiveEnd as NSDate
        )
        dividendRequest.sortDescriptors = [
            NSSortDescriptor(key: "paymentDate", ascending: true),
            NSSortDescriptor(key: "id", ascending: true)
        ]

        var remainingDividendAllowance = dividendAllowance

        for dividend in try context.fetch(dividendRequest) {
            let gross = (dividend.grossAmountGBP ?? .zero).decimalValue
            let withholding = (dividend.withholdingTaxGBP ?? .zero).decimalValue
            let oldTax = (dividend.estimatedDividendTaxGBP ?? .zero).decimalValue
            let allowanceUsed = min(gross, remainingDividendAllowance)
            remainingDividendAllowance = max(.zero, remainingDividendAllowance - allowanceUsed)
            let taxableDividend = max(.zero, gross - allowanceUsed)
            let newTax = DividendForeignTaxCredit.ukTax(
                beforeCredit: taxableDividend * dividendRate,
                withheld: withholding,
                treatyAmount: dividend.withholdingEstimateAmountGBP?.decimalValue
            )
            guard withholding + newTax <= gross else {
                throw TaxYearRecalculationError.dividendTaxesExceedGross
            }
            dividend.estimatedDividendTaxGBP = NSDecimalNumber(decimal: newTax)
            dividend.netAmountGBP = NSDecimalNumber(decimal: gross - withholding - newTax)

            if let portfolio = dividend.portfolio {
                let cash = (portfolio.cashBalanceGBP ?? .zero).decimalValue
                portfolio.cashBalanceGBP = NSDecimalNumber(decimal: cash + oldTax - newTax)
            }

            guard let dividendID = dividend.id else { continue }
            let taxRequest: NSFetchRequest<TaxTransaction> = TaxTransaction.fetchRequest()
            taxRequest.fetchLimit = 1
            taxRequest.predicate = NSPredicate(
                format: "dividendRecordID == %@",
                dividendID as NSUUID
            )
            if let taxRecord = try context.fetch(taxRequest).first {
                taxRecord.taxableAmountGBP = NSDecimalNumber(decimal: taxableDividend)
                taxRecord.estimatedTaxGBP = NSDecimalNumber(decimal: newTax)
                taxRecord.taxRulesVersion = "2.2"
            }
        }

        let portfolioRequest: NSFetchRequest<Portfolio> = Portfolio.fetchRequest()
        let cashHistory = PortfolioCashHistoryService()
        let snapshotService = PortfolioPerformanceSnapshotService()

        for portfolio in try context.fetch(portfolioRequest) {
            try portfolio.refreshTaxPaidTotal(in: context)

            let cash = try cashHistory.currentCashBalance(
                for: portfolio,
                in: context
            )
            portfolio.cashBalanceGBP = NSDecimalNumber(decimal: cash)

            try snapshotService.repairSnapshots(
                for: portfolio,
                from: startDate,
                using: cashHistory,
                in: context
            )
        }
    }
}
