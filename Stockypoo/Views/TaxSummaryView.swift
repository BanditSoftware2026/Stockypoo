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

    @State private var selectedTaxYear: String?

    private var currentTaxYear: String {
        let date = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let year = calendar.component(.year, from: date)
        let start = calendar.date(
            from: DateComponents(year: year, month: 4, day: 6)
        )!
        let startYear = date >= start ? year : year - 1
        return String(format: "%d/%02d", startYear, (startYear + 1) % 100)
    }

    private var availableTaxYears: [String] {
        let years = Set(taxTransactions.compactMap { $0.taxYear })
        return Array(years.union([currentTaxYear])).sorted(by: >)
    }

    private var displayedTaxYear: String {
        guard let selectedTaxYear,
              availableTaxYears.contains(selectedTaxYear) else {
            return currentTaxYear
        }
        return selectedTaxYear
    }

    private var recordsForSelectedYear: [TaxTransaction] {
        taxTransactions.filter { $0.taxYear == displayedTaxYear }
    }

    private var capitalGainsRecords: [TaxTransaction] {
        recordsForSelectedYear.filter { $0.eventType == .capitalGain }
    }

    private var dividendRecords: [TaxTransaction] {
        recordsForSelectedYear.filter { $0.eventType == .dividend }
    }

    private var totalRealisedGainLossGBP: Decimal {
        capitalGainsRecords.reduce(.zero) {
            $0 + (($1.taxableAmountGBP ?? .zero).decimalValue)
        }
    }

    private var exemptionAppliedGBP: Decimal {
        min(
            max(.zero, totalRealisedGainLossGBP),
            RealisedGainLossProcessingService.defaultAnnualExemptionGBP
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
        dividendRecords.reduce(.zero) {
            $0 + (($1.estimatedTaxGBP ?? .zero).decimalValue)
        }
    }

    private var totalEstimatedTaxGBP: Decimal {
        estimatedCapitalGainsTaxGBP + estimatedDividendTaxGBP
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

    private func estimatedTax(for portfolio: Portfolio) -> Decimal {
        records(for: portfolio).reduce(.zero) {
            $0 + (($1.estimatedTaxGBP ?? .zero).decimalValue)
        }
    }

    var body: some View {
        List {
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
                    Text("ESTIMATED TAX LIABILITY")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(.secondary)

                    Text(totalEstimatedTaxGBP, format: .currency(code: "GBP"))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                        .monospacedDigit()

                    HStack {
                        Text("Capital gains tax")
                        Spacer()
                        Text(estimatedCapitalGainsTaxGBP, format: .currency(code: "GBP"))
                            .monospacedDigit()
                    }
                    .font(.subheadline)

                    HStack {
                        Text("Dividend tax")
                        Spacer()
                        Text(estimatedDividendTaxGBP, format: .currency(code: "GBP"))
                            .monospacedDigit()
                    }
                    .font(.subheadline)
                }
                .padding(.vertical, 6)
            }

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
                HStack {
                    Text("Estimated CGT rate")
                    Spacer()
                    Text(
                        RealisedGainLossProcessingService.defaultCapitalGainsTaxRate,
                        format: .percent
                    )
                    .monospacedDigit()
                }
            } header: {
                Text("Capital gains calculation")
            } footer: {
                Text("The £5,000 exemption is shared across all portfolios in this installation. Gains and losses are combined for the selected UK tax year.")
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
                Text("Estimated tax is attributed to the portfolio and sale or dividend record that generated it. A later loss can reduce the shared annual liability, so an individual portfolio's contribution may be negative.")
            }

            Section {
                HStack {
                    Text("Capital gains tax")
                    Spacer()
                    Text("40%")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("Annual CGT exemption")
                    Spacer()
                    Text(RealisedGainLossProcessingService.defaultAnnualExemptionGBP, format: .currency(code: "GBP"))
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("UK tax year")
                    Spacer()
                    Text("6 April – 5 April")
                        .foregroundColor(.secondary)
                }
            } header: {
                Text("Simulation rules")
            } footer: {
                Text("These are simplified Stockypoo simulation settings, not a calculation of real-world tax or a tax return.")
            }
        }
        .listStyle(.insetGrouped)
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
        }
    }

    private func summaryRow(title: String, amount: Decimal) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(amount, format: .currency(code: "GBP"))
                .monospacedDigit()
                .foregroundColor(amount < .zero ? .red : .primary)
        }
    }

    private func portfolioTaxRow(_ portfolio: Portfolio) -> some View {
        let gainLoss = realisedGainLoss(for: portfolio)
        let tax = estimatedTax(for: portfolio)
        let reserve = (portfolio.taxReserveGBP ?? .zero).decimalValue

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(portfolio.name ?? "Untitled Portfolio")
                    .font(.headline)
                Spacer()
                Text(tax, format: .currency(code: "GBP"))
                    .font(.headline)
                    .monospacedDigit()
            }

            HStack {
                Text("Realised gain / loss")
                Spacer()
                Text(gainLoss, format: .currency(code: "GBP"))
                    .monospacedDigit()
                    .foregroundColor(gainLoss < .zero ? .red : .secondary)
            }
            .font(.caption)

            HStack {
                Text("Current tax reserve · all recorded years")
                Spacer()
                Text(reserve, format: .currency(code: "GBP"))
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
        NavigationView {
            TaxSummaryView()
        }
        .environment(
            \.managedObjectContext,
            PersistenceController.shared.container.viewContext
        )
    }
}
