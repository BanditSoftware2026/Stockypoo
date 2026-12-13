import SwiftUI
import CoreData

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
                if taxYears.isEmpty {
                    Text("No tax years have been configured.")
                        .foregroundColor(.secondary)
                } else {
                    Picker("Financial year", selection: $selectedTaxYear) {
                        ForEach(Array(taxYears), id: \.objectID) { rules in
                            Text(rules.taxYear ?? "Unknown")
                                .tag(rules.taxYear as String?)
                        }
                    }
                    TextField("Annual CGT exemption (£)", text: $exemptionText)
                        .keyboardType(.decimalPad)
                    TextField("Capital gains tax rate (%)", text: $capitalGainsRateText)
                        .keyboardType(.decimalPad)
                    TextField("Dividend tax rate (%)", text: $dividendRateText)
                        .keyboardType(.decimalPad)
                    Text("All dividend income is taxable. There is no dividend allowance in this simulation.")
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
                Text("Each financial year has its own flat tax rates and CGT exemption. Changes recalculate tax on existing transactions in that year, across all portfolios.")
            }

            Section {
                TextField("Buy commission (%)", text: $buyCommissionText)
                    .keyboardType(.decimalPad)
                TextField("Sell commission (%)", text: $sellCommissionText)
                    .keyboardType(.decimalPad)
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
            Text("Tax estimates and portfolio tax reserves have been recalculated for the selected financial year.")
        }
    }

    private func loadFields() {
        guard let rules = selectedRules ?? taxYears.first else { return }
        if selectedTaxYear == nil {
            selectedTaxYear = rules.taxYear
        }
        exemptionText = decimalText(rules.annualCGTExemptionGBP?.decimalValue ?? 5000)
        capitalGainsRateText = percentageText(rules.capitalGainsTaxRate?.decimalValue ?? 0.40)
        dividendRateText = percentageText(rules.dividendTaxRate?.decimalValue ?? 0)
        if let settings {
            buyCommissionText = percentageText(settings.buyCommissionRate?.decimalValue ?? 0.005)
            sellCommissionText = percentageText(settings.sellCommissionRate?.decimalValue ?? 0.005)
        }
    }

    private func saveSettings() {
        guard let rules = selectedRules,
              let settings,
              let exemption = decimal(exemptionText),
              let capitalRate = decimal(capitalGainsRateText),
              let dividendRate = decimal(dividendRateText),
              let buyRate = decimal(buyCommissionText),
              let sellRate = decimal(sellCommissionText) else {
            errorMessage = "Enter valid numbers in every field."
            return
        }

        guard exemption >= .zero,
              (0...100).contains(capitalRate),
              (0...100).contains(dividendRate),
              (0...100).contains(buyRate),
              (0...100).contains(sellRate) else {
            errorMessage = "The exemption cannot be negative and each rate must be between 0% and 100%."
            return
        }

        rules.annualCGTExemptionGBP = NSDecimalNumber(decimal: exemption)
        rules.capitalGainsTaxRate = NSDecimalNumber(decimal: capitalRate / 100)
        rules.dividendTaxRate = NSDecimalNumber(decimal: dividendRate / 100)
        rules.rulesVersion = "2.1"
        rules.updatedAt = Date()

        settings.buyCommissionRate = NSDecimalNumber(decimal: buyRate / 100)
        settings.sellCommissionRate = NSDecimalNumber(decimal: sellRate / 100)
        settings.updatedAt = Date()

        do {
            try TaxYearRecalculationService().recalculate(rules, in: context)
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
              let newStart = Calendar(identifier: .gregorian).date(byAdding: .year, value: 1, to: oldStart),
              let newEnd = Calendar(identifier: .gregorian).date(byAdding: .year, value: 1, to: oldEnd) else {
            errorMessage = "The next financial year could not be created."
            return
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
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
            dividendTaxRate: latest.dividendTaxRate?.decimalValue ?? 0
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

/// Rebuilds the selected year's derived tax records from the transaction and
/// dividend ledgers, then refreshes every portfolio's tax reserve.
struct TaxYearRecalculationService {

    func recalculate(_ rules: TaxYearRules, in context: NSManagedObjectContext) throws {
        guard let taxYear = rules.taxYear,
              let startDate = rules.startDate,
              let endDate = rules.endDate else { return }

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let exclusiveEnd = utcCalendar.date(
            byAdding: .day,
            value: 1,
            to: endDate
        ) ?? endDate.addingTimeInterval(86_400)

        let salesRequest = NSFetchRequest<TradeTransaction>(entityName: "TradeTransaction")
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
            let oldCGTRequest = NSFetchRequest<TaxTransaction>(entityName: "TaxTransaction")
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
        let dividendRequest = NSFetchRequest<DividendRecord>(entityName: "DividendRecord")
        dividendRequest.predicate = NSPredicate(
            format: "paymentDate >= %@ AND paymentDate < %@",
            startDate as NSDate,
            exclusiveEnd as NSDate
        )

        for dividend in try context.fetch(dividendRequest) {
            let gross = (dividend.grossAmountGBP ?? .zero).decimalValue
            let withholding = (dividend.withholdingTaxGBP ?? .zero).decimalValue
            let oldTax = (dividend.estimatedDividendTaxGBP ?? .zero).decimalValue
            let newTax = gross * dividendRate
            dividend.estimatedDividendTaxGBP = NSDecimalNumber(decimal: newTax)
            dividend.netAmountGBP = NSDecimalNumber(decimal: gross - withholding - newTax)

            if let portfolio = dividend.portfolio {
                let cash = (portfolio.cashBalanceGBP ?? .zero).decimalValue
                portfolio.cashBalanceGBP = NSDecimalNumber(decimal: cash + oldTax - newTax)
            }

            guard let dividendID = dividend.id else { continue }
            let taxRequest = NSFetchRequest<TaxTransaction>(entityName: "TaxTransaction")
            taxRequest.fetchLimit = 1
            taxRequest.predicate = NSPredicate(
                format: "dividendRecordID == %@",
                dividendID as NSUUID
            )
            if let taxRecord = try context.fetch(taxRequest).first {
                taxRecord.taxableAmountGBP = NSDecimalNumber(decimal: gross)
                taxRecord.estimatedTaxGBP = NSDecimalNumber(decimal: newTax)
                taxRecord.taxRulesVersion = rules.rulesVersion ?? "2.1"
            }
        }

        let portfolioRequest = NSFetchRequest<Portfolio>(entityName: "Portfolio")
        for portfolio in try context.fetch(portfolioRequest) {
            let recordsRequest = NSFetchRequest<TaxTransaction>(entityName: "TaxTransaction")
            recordsRequest.predicate = NSPredicate(format: "portfolio == %@", portfolio)
            let records = try context.fetch(recordsRequest)
            let reserve = records.reduce(Decimal.zero) {
                $0 + (($1.estimatedTaxGBP ?? .zero).decimalValue)
            }
            portfolio.taxReserveGBP = NSDecimalNumber(decimal: reserve)
        }
    }
}
