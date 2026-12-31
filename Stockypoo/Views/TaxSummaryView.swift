import SwiftUI
import CoreData

struct TaxSummaryView: View {

    @Environment(\.dismiss) private var dismiss

    @FetchRequest(
        sortDescriptors: [
            NSSortDescriptor(key: "taxYear", ascending: false),
            NSSortDescriptor(key: "createdAt", ascending: true)
        ],
        animation: .default
    )
    private var taxTransactions: FetchedResults<TaxTransaction>

    @FetchRequest(
        sortDescriptors: [
            NSSortDescriptor(key: "createdAt", ascending: true)
        ],
        animation: .default
    )
    private var portfolios: FetchedResults<Portfolio>

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "startDate", ascending: false)],
        animation: .default
    )
    private var taxYearRules: FetchedResults<TaxYearRules>

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: true)],
        predicate: NSPredicate(format: "settingsKey == %@", "default"),
        animation: .default
    )
    private var simulationSettings: FetchedResults<SimulationSettings>

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: false)],
        animation: .default
    )
    private var banditBankEntries: FetchedResults<BanditBankEntry>

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "paymentDate", ascending: true)],
        animation: .default
    )
    private var dividendPayments: FetchedResults<DividendRecord>

    @State private var selectedTaxYear: String?
    @State private var showingSettings = false

    private var currentTaxYear: String {
        let date = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!

        let year = calendar.component(.year, from: date)
        let start = calendar.date(
            from: DateComponents(year: year, month: 4, day: 6)
        )!
        let startYear = date >= start ? year : year - 1
        return String(format: "%d/%02d", startYear, (startYear + 1) % 100)
    }

    private var availableTaxYears: [String] {
        let transactionYears = Set(taxTransactions.compactMap { $0.taxYear })
        let configuredYears = Set(taxYearRules.compactMap { $0.taxYear })
        return Array(transactionYears.union(configuredYears).union([currentTaxYear])).sorted(by: >)
    }

    private var displayedTaxYear: String {
        guard let selectedTaxYear,
              availableTaxYears.contains(selectedTaxYear) else {
            return currentTaxYear
        }
        return selectedTaxYear
    }

    private var selectedRules: TaxYearRules? {
        taxYearRules.first { $0.taxYear == displayedTaxYear }
    }

    private var capitalGainsTaxRate: Decimal {
        selectedRules?.capitalGainsTaxRate?.decimalValue
            ?? RealisedGainLossProcessingService.defaultCapitalGainsTaxRate
    }

    private var annualCGTExemptionGBP: Decimal {
        selectedRules?.annualCGTExemptionGBP?.decimalValue
            ?? RealisedGainLossProcessingService.defaultAnnualExemptionGBP
    }

    private var dividendTaxRate: Decimal {
        selectedRules?.dividendTaxRate?.decimalValue ?? .zero
    }

    private var dividendAllowanceGBP: Decimal {
        selectedRules?.dividendAllowanceGBP?.decimalValue ?? 500
    }

    private var dividendAllowanceAppliedGBP: Decimal {
        min(grossDividendIncomeGBP, dividendAllowanceGBP)
    }

    private var taxableDividendIncomeGBP: Decimal {
        max(.zero, grossDividendIncomeGBP - dividendAllowanceAppliedGBP)
    }

    private var dividendPaymentsForSelectedYear: [DividendRecord] {
        guard let startDate = selectedRules?.startDate,
              let endDate = selectedRules?.endDate else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let exclusiveEnd = calendar.date(byAdding: .day, value: 1, to: endDate) ?? endDate
        return dividendPayments.filter {
            guard let paymentDate = $0.paymentDate else { return false }
            return paymentDate >= startDate && paymentDate < exclusiveEnd
        }
    }

    private var buyCommissionRate: Decimal {
        (simulationSettings.first?.buyCommissionRate ?? NSDecimalNumber(string: "0.005")).decimalValue
    }

    private var sellCommissionRate: Decimal {
        (simulationSettings.first?.sellCommissionRate ?? NSDecimalNumber(string: "0.005")).decimalValue
    }

    private var totalBanditBankFeesGBP: Decimal {
        banditBankEntries.reduce(.zero) {
            $0 + (($1.feeAmountGBP ?? .zero).decimalValue)
        }
    }

    private var grossDividendIncomeGBP: Decimal {
        dividendPaymentsForSelectedYear.reduce(.zero) {
            $0 + (($1.grossAmountGBP ?? .zero).decimalValue)
        }
    }

    private var recordsForSelectedYear: [TaxTransaction] {
        taxTransactions.filter { $0.taxYear == displayedTaxYear }
    }

    private var capitalGainsRecords: [TaxTransaction] {
        recordsForSelectedYear.filter { $0.eventType == .capitalGain }
    }

    /// Same order RealisedGainLossProcessingService allocates tax: sale date, then ID.
    private var sortedCapitalGainsRecords: [TaxTransaction] {
        capitalGainsRecords.sorted {
            let lhs = $0.relatedTransaction?.executedAt ?? .distantPast
            let rhs = $1.relatedTransaction?.executedAt ?? .distantPast
            if lhs != rhs { return lhs < rhs }
            return ($0.relatedTransactionID?.uuidString ?? "")
                < ($1.relatedTransactionID?.uuidString ?? "")
        }
    }

    private var totalRealisedGainLossGBP: Decimal {
        capitalGainsRecords.reduce(.zero) {
            $0 + (($1.taxableAmountGBP ?? .zero).decimalValue)
        }
    }

    private var exemptionAppliedGBP: Decimal {
        min(
            max(.zero, totalRealisedGainLossGBP),
            annualCGTExemptionGBP
        )
    }

    private var taxableCapitalGainGBP: Decimal {
        max(.zero, totalRealisedGainLossGBP - exemptionAppliedGBP)
    }

    private var estimatedCapitalGainsTaxGBP: Decimal {
        capitalGainsRecords.reduce(.zero) {
            $0 + (($1.estimatedTaxGBP ?? .zero).decimalValue)
        }
    }

    private var estimatedDividendTaxGBP: Decimal {
        dividendPaymentsForSelectedYear.reduce(.zero) {
            $0 + (($1.estimatedDividendTaxGBP ?? .zero).decimalValue)
        }
    }

    private var totalEstimatedTaxGBP: Decimal {
        estimatedCapitalGainsTaxGBP + estimatedDividendTaxGBP
    }

    private var totalWithholdingTaxGBP: Decimal {
        dividendPaymentsForSelectedYear.reduce(.zero) {
            $0 + (($1.withholdingTaxGBP ?? .zero).decimalValue)
        }
    }

    private var withholdingSummary: DividendWithholdingSummary {
        DividendWithholdingSummary(items: dividendPaymentsForSelectedYear.map {
            DividendWithholdingSummary.Item(
                estimateGBP: $0.withholdingEstimateAmountGBP?.decimalValue,
                paymentDate: $0.paymentDate,
                datasetVersion: $0.withholdingEstimateDatasetVersion
            )
        })
    }

    private var withholdingEstimateSection: some View {
        let summary = withholdingSummary
        return Section {
            HStack {
                Text("Treaty-rate estimate")
                Spacer()
                if summary.estimatedCount > 0 {
                    Text(summary.totalGBP, format: .currency(code: CurrencyCode.gbp))
                        .monospacedDigit()
                } else {
                    Text("Unavailable")
                        .foregroundColor(.secondary)
                }
            }
        } footer: {
            Text("Newer estimates are included in Withholding tax, deducted from cash and credited against dividend tax. Older ones are for information only. Estimates cover \(summary.estimatedCount) of \(summary.dividendCount) dividends this tax year; \(summary.backfilledCount) were paid before the rates used were published. The listing country is used as a proxy, ADRs and special dividends may not be detected, and actual deductions can differ.")
        }
    }

    private var totalTaxPaidGBP: Decimal {
        totalEstimatedTaxGBP + totalWithholdingTaxGBP
    }

    private func records(for portfolio: Portfolio) -> [TaxTransaction] {
        recordsForSelectedYear.filter { $0.portfolio?.objectID == portfolio.objectID }
    }

    private func realisedGainLoss(for portfolio: Portfolio) -> Decimal {
        records(for: portfolio)
            .filter { $0.eventType == .capitalGain }
            .reduce(.zero) {
                $0 + (($1.taxableAmountGBP ?? .zero).decimalValue)
            }
    }

    private func taxPaid(for portfolio: Portfolio) -> Decimal {
        let capitalGainsTax = records(for: portfolio)
            .filter { $0.eventType == .capitalGain }
            .reduce(Decimal.zero) {
                $0 + (($1.estimatedTaxGBP ?? .zero).decimalValue)
            }
        let dividendTax = dividendPaymentsForSelectedYear
            .filter { $0.portfolio?.objectID == portfolio.objectID }
            .reduce(Decimal.zero) {
                $0
                    + (($1.withholdingTaxGBP ?? .zero).decimalValue)
                    + (($1.estimatedDividendTaxGBP ?? .zero).decimalValue)
            }
        return capitalGainsTax + dividendTax
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    DividendWithholdingRatesView()
                } label: {
                    Label("Dividend withholding tax rates", systemImage: "globe.europe.africa")
                }
            }

            Section {
                Picker("Tax year", selection: Binding(
                    get: { displayedTaxYear },
                    set: { selectedTaxYear = $0 }
                )) {
                    ForEach(availableTaxYears, id: \.self) { year in
                        Text(year).tag(year)
                    }
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("TAX PAID THIS TAX YEAR")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(.secondary)

                    Text(totalTaxPaidGBP, format: .currency(code: CurrencyCode.gbp))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                        .monospacedDigit()

                    HStack {
                        Text("Capital gains tax")
                        Spacer()
                        Text(estimatedCapitalGainsTaxGBP, format: .currency(code: CurrencyCode.gbp))
                            .monospacedDigit()
                    }
                    .font(.subheadline)

                    HStack {
                        Text("Dividend tax")
                        Spacer()
                        Text(estimatedDividendTaxGBP, format: .currency(code: CurrencyCode.gbp))
                            .monospacedDigit()
                    }
                    .font(.subheadline)

                    HStack {
                        Text("Withholding tax")
                        Spacer()
                        Text(totalWithholdingTaxGBP, format: .currency(code: CurrencyCode.gbp))
                            .monospacedDigit()
                    }
                    .font(.subheadline)
                }
                .padding(.vertical, 6)
            }

            withholdingEstimateSection

            Section {
                summaryRow(
                    title: "Net realised gains / losses",
                    amount: totalRealisedGainLossGBP
                )
                summaryRow(
                    title: "Annual exemption applied",
                    amount: -exemptionAppliedGBP
                )
                summaryRow(
                    title: "Taxable capital gains",
                    amount: taxableCapitalGainGBP
                )
                summaryRow(
                    title: "Gross dividend income",
                    amount: grossDividendIncomeGBP
                )
                summaryRow(
                    title: "Dividend allowance applied",
                    amount: -dividendAllowanceAppliedGBP
                )
                summaryRow(
                    title: "Taxable dividend income",
                    amount: taxableDividendIncomeGBP
                )
                HStack {
                    Text("Estimated dividend tax rate")
                    Spacer()
                    Text(dividendTaxRate, format: .percent)
                        .monospacedDigit()
                }
                HStack {
                    Text("Estimated CGT rate")
                    Spacer()
                    Text(
                        capitalGainsTaxRate,
                        format: .percent
                    )
                    .monospacedDigit()
                }
            } header: {
                Text("Capital gains calculation")
            } footer: {
                Text("The \(annualCGTExemptionGBP.formatted(.currency(code: CurrencyCode.gbp))) capital gains exemption and \(dividendAllowanceGBP.formatted(.currency(code: CurrencyCode.gbp))) dividend allowance are each shared across all portfolios for the selected UK tax year.")
            }

            Section {
                if sortedCapitalGainsRecords.isEmpty {
                    Text("No sales recorded in this tax year.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(sortedCapitalGainsRecords, id: \.objectID) { record in
                        NavigationLink {
                            SaleTaxBreakdownView(
                                record: record,
                                yearRecords: sortedCapitalGainsRecords,
                                annualExemptionGBP: annualCGTExemptionGBP,
                                taxRate: capitalGainsTaxRate
                            )
                        } label: {
                            saleRow(record)
                        }
                    }
                }
            } header: {
                Text("Sales")
            } footer: {
                Text("Tap a sale to see how its cost and tax were worked out.")
            }

            Section {
                if portfolios.isEmpty {
                    Text("No portfolios have been created.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(Array(portfolios), id: \.objectID) { portfolio in
                        NavigationLink(
                            destination: PortfolioDetailView(portfolio: portfolio)
                        ) {
                            portfolioTaxRow(portfolio)
                        }
                    }
                }
            } header: {
                Text("Portfolio contributions")
            } footer: {
                Text("Tax is deducted from portfolio cash when a dividend or sale is recorded. A later loss can reverse some previously deducted capital gains tax, so an individual portfolio's contribution may be negative.")
            }

            Section {
                HStack {
                    Text("Capital gains tax rate")
                    Spacer()
                    Text(capitalGainsTaxRate, format: .percent)
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("Annual CGT exemption")
                    Spacer()
                    Text(annualCGTExemptionGBP, format: .currency(code: CurrencyCode.gbp))
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("Dividend tax rate")
                    Spacer()
                    Text(dividendTaxRate, format: .percent)
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("Dividend allowance")
                    Spacer()
                    Text(dividendAllowanceGBP, format: .currency(code: CurrencyCode.gbp))
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("Bandit Bank buy charge")
                    Spacer()
                    Text(buyCommissionRate, format: .percent)
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("Bandit Bank sell charge")
                    Spacer()
                    Text(sellCommissionRate, format: .percent)
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("Total fees collected by Bandit Bank")
                    Spacer()
                    Text(totalBanditBankFeesGBP, format: .currency(code: CurrencyCode.gbp))
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("UK tax year")
                    Spacer()
                    Text("6 April – 5 April")
                        .foregroundColor(.secondary)
                }
            } header: {
                Text("Rates and thresholds")
            } footer: {
                Text("These are simplified Stockypoo simulation settings, not a calculation of real-world tax or a tax return. Rates are specific to the selected financial year; Bandit Bank charges apply to new trades only.")
            }
        }
        .listStyle(.insetGrouped)
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                TaxSettingsView()
            }
        }
        .navigationTitle("Tax Summary")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    dismiss()
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .accessibilityHint("Return to the portfolios screen")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .accessibilityHint("Edit tax rates, thresholds and Bandit Bank charges")
            }
        }
    }

    private func summaryRow(title: String, amount: Decimal) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(amount, format: .currency(code: CurrencyCode.gbp))
                .monospacedDigit()
                .foregroundColor(amount < .zero ? .red : .primary)
        }
    }

    private func saleRow(_ record: TaxTransaction) -> some View {
        let sale = record.relatedTransaction
        let gain = (record.taxableAmountGBP ?? .zero).decimalValue
        let tax = (record.estimatedTaxGBP ?? .zero).decimalValue

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(sale?.stock?.symbol ?? "Sale")
                    .font(.headline)
                Spacer()
                Text(gain, format: .currency(code: CurrencyCode.gbp))
                    .monospacedDigit()
                    .foregroundColor(gain < .zero ? .red : .primary)
            }
            HStack {
                Text("\(saleDateText(sale?.executedAt)) · \(record.portfolio?.name ?? "Portfolio")")
                Spacer()
                Text("Tax \(tax.formatted(.currency(code: CurrencyCode.gbp)))")
                    .monospacedDigit()
            }
            .font(.caption)
            .foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func saleDateText(_ date: Date?) -> String {
        date?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown date"
    }

    private func portfolioTaxRow(_ portfolio: Portfolio) -> some View {
        let gainLoss = realisedGainLoss(for: portfolio)
        let tax = taxPaid(for: portfolio)
        let taxPaid = (portfolio.taxPaidGBP ?? .zero).decimalValue

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(portfolio.name ?? "Untitled Portfolio")
                    .font(.headline)
                Spacer()
                Text(tax, format: .currency(code: CurrencyCode.gbp))
                    .font(.headline)
                    .monospacedDigit()
            }

            HStack {
                Text("Realised gain / loss")
                Spacer()
                Text(gainLoss, format: .currency(code: CurrencyCode.gbp))
                    .monospacedDigit()
                    .foregroundColor(gainLoss < .zero ? .red : .secondary)
            }
            .font(.caption)

            HStack {
                Text("Tax Paid · all recorded years")
                Spacer()
                Text(taxPaid, format: .currency(code: CurrencyCode.gbp))
                    .monospacedDigit()
            }
            .font(.caption)
            .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }
}

struct TaxSummaryView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            TaxSummaryView()
        }
        .environment(
            \.managedObjectContext,
            PersistenceController.shared.container.viewContext
        )
    }
}


/// How one sale sits inside the tax year's running capital gains total.
/// RealisedGainLossProcessingService allocates tax sale by sale in date order, so the
/// tax on a sale is the change it makes to the year's total liability.
struct SaleTaxAllocation: Equatable {
    let gainBeforeGBP: Decimal
    let gainAfterGBP: Decimal
    let annualExemptionGBP: Decimal

    var exemptionUsedBeforeGBP: Decimal {
        min(max(.zero, gainBeforeGBP), annualExemptionGBP)
    }

    var exemptionUsedAfterGBP: Decimal {
        min(max(.zero, gainAfterGBP), annualExemptionGBP)
    }

    /// Positive when the sale used up exemption, negative when a loss freed some.
    var exemptionUsedBySaleGBP: Decimal {
        exemptionUsedAfterGBP - exemptionUsedBeforeGBP
    }

    var taxableGainAfterGBP: Decimal {
        max(.zero, gainAfterGBP - annualExemptionGBP)
    }

    /// `gains` are the year's sale gains in the order tax is allocated.
    static func make(
        gains: [Decimal],
        index: Int,
        annualExemptionGBP: Decimal
    ) -> SaleTaxAllocation? {
        guard gains.indices.contains(index) else { return nil }
        let before = gains[..<index].reduce(Decimal.zero, +)
        return SaleTaxAllocation(
            gainBeforeGBP: before,
            gainAfterGBP: before + gains[index],
            annualExemptionGBP: annualExemptionGBP
        )
    }
}

/// Tap-through from the Tax Summary: how one sale's cost, gain and tax were worked out.
struct SaleTaxBreakdownView: View {
    @Environment(\.managedObjectContext) private var context

    let record: TaxTransaction
    /// The tax year's capital gains records in allocation order.
    let yearRecords: [TaxTransaction]
    let annualExemptionGBP: Decimal
    let taxRate: Decimal

    @State private var explanation: Section104SaleExplanation?
    @State private var explanationUnavailable = false

    private var sale: TradeTransaction? { record.relatedTransaction }
    private var gain: Decimal { (record.taxableAmountGBP ?? .zero).decimalValue }
    private var tax: Decimal { (record.estimatedTaxGBP ?? .zero).decimalValue }
    private var assetType: AssetType { sale?.stock?.assetType ?? .stock }

    private var allocation: SaleTaxAllocation? {
        guard let index = yearRecords.firstIndex(where: { $0.objectID == record.objectID }) else {
            return nil
        }
        return SaleTaxAllocation.make(
            gains: yearRecords.map { ($0.taxableAmountGBP ?? .zero).decimalValue },
            index: index,
            annualExemptionGBP: annualExemptionGBP
        )
    }

    var body: some View {
        List {
            Section {
                row("Investment", sale?.stock?.symbol ?? "Unknown")
                row("Portfolio", record.portfolio?.name ?? "Unknown")
                row(
                    "Sold on",
                    sale?.executedAt?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown"
                )
                if let explanation {
                    row("\(assetType.unitNamePlural.capitalized) sold", Self.shares(explanation.quantity))
                }
            }

            Section {
                if let explanation {
                    moneyRow("Net proceeds", explanation.netProceedsGBP)
                    moneyRow("Cost of \(assetType.unitNamePlural) sold", explanation.allowableCostGBP)
                }
                moneyRow("Gain / loss", gain, emphasised: true)
            } header: {
                Text("How the gain was calculated")
            }

            if let explanation {
                Section {
                    Section104BreakdownRows(explanation: explanation, assetType: assetType)
                } header: {
                    Text("How the cost was matched")
                } footer: {
                    Text("UK matching rules treat all your portfolios as one owner, so the pool's average cost covers this investment everywhere you hold it.")
                }
            } else if explanationUnavailable {
                Section {
                    Text("The cost breakdown isn't available for this sale.")
                        .foregroundColor(.secondary)
                }
            }

            if let allocation {
                Section {
                    moneyRow("Gains this tax year, to and including this sale", allocation.gainAfterGBP)
                    moneyRow("Annual exemption", allocation.annualExemptionGBP)
                    moneyRow("Exemption used by this sale", allocation.exemptionUsedBySaleGBP)
                    moneyRow("Taxable gains so far", allocation.taxableGainAfterGBP)
                    HStack {
                        Text("Tax rate")
                        Spacer()
                        Text(taxRate, format: .percent)
                            .monospacedDigit()
                    }
                    moneyRow("Tax on this sale", tax, emphasised: true)
                } header: {
                    Text("How the tax was worked out")
                } footer: {
                    Text("Tax is built up sale by sale in date order, so the tax on a sale is the change it made to the year's total. A later loss can show as a negative amount on that later sale. These are simplified simulation settings, not real-world tax advice.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Sale tax")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: loadExplanation)
    }

    private func loadExplanation() {
        guard explanation == nil,
              let stock = sale?.stock,
              let saleID = sale?.id else {
            explanationUnavailable = sale == nil
            return
        }
        do {
            let history = try Section104GainCalculator().calculate(for: stock, in: context)
            explanation = history.explanations[saleID]
            explanationUnavailable = explanation == nil
        } catch {
            explanationUnavailable = true
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
        }
    }

    private func moneyRow(_ title: String, _ amount: Decimal, emphasised: Bool = false) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(amount, format: .currency(code: CurrencyCode.gbp))
                .monospacedDigit()
                .foregroundColor(amount < .zero ? .red : .primary)
        }
        .fontWeight(emphasised ? .semibold : .regular)
    }

    private static func shares(_ quantity: Decimal) -> String {
        quantity.formatted(.number.precision(.fractionLength(0...4)))
    }
}
