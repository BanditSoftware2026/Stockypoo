import SwiftUI

struct DividendWithholdingRatesView: View {
    @State private var dataset: DividendWithholdingRateDataset?
    @State private var lastDownloaded: Date?
    @State private var isLoading = false
    @State private var errorMessage: String?

    private let service = DividendWithholdingRateService()

    private var sortedRecords: [DividendWithholdingRateRecord] {
        dataset?.records.sorted { $0.sourceCountry < $1.sourceCountry } ?? []
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("UK-resident individual investors")
                        .font(.headline)
                    Text("Ordinary portfolio dividends")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("These are treaty maximum rates, not a prediction of the amount your broker will deduct.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }

            Section("Country rates") {
                if isLoading && dataset == nil {
                    HStack {
                        ProgressView()
                        Text("Loading published rates…")
                            .foregroundStyle(.secondary)
                    }
                } else if sortedRecords.isEmpty {
                    Text("No country rates are currently available.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(sortedRecords, id: \.sourceCountry) { record in
                        rateRow(record)
                    }
                }
            }

            if let dataset {
                Section("Data source") {
                    LabeledContent("Investor residence", value: dataset.investorResidenceCountry)
                    LabeledContent("Authority", value: dataset.sourceAuthority)
                    LabeledContent("Last published", value: dataset.generatedAt)
                    if let lastDownloaded {
                        LabeledContent(
                            "Last downloaded",
                            value: lastDownloaded.formatted(date: .abbreviated, time: .shortened)
                        )
                    }
                    LabeledContent("Dataset version", value: String(dataset.schemaVersion))
                }

                Section {
                    Text("A treaty rate is generally a ceiling on source-country tax under the relevant agreement. Actual deductions can differ because of domestic law, eligibility, account type, distribution type and broker processing. Use your broker statement as the record of tax actually withheld.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("Australian dividends require separate treatment for franked and unfranked amounts. This table must not be applied blindly to every distribution.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Important")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Dividend Withholding Rates")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await loadRates(forceRefresh: true) }
                } label: {
                    if isLoading {
                        ProgressView()
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(isLoading)
                .accessibilityHint("Download the latest published withholding rates")
            }
        }
        .task {
            await loadRates(forceRefresh: false)
        }
    }

    @ViewBuilder
    private func rateRow(_ record: DividendWithholdingRateRecord) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(countryName(for: record.sourceCountry))
                    .font(.body.weight(.medium))
                Text(record.sourceCountry.uppercased())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Effective from \(effectiveDateText(record))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let note = rateNote(for: record.sourceCountry) {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let reference = record.hmrcManualReference {
                    Text("HMRC reference: \(reference)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(record.treatyRate, format: .percent.precision(.fractionLength(0...2)))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                Text(record.reviewStatus == "verified" ? "Verified" : "Review required")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(record.reviewStatus == "verified" ? .green : .orange)
            }
        }
        .padding(.vertical, 3)
    }

    private func effectiveDateText(_ record: DividendWithholdingRateRecord) -> String {
        guard let date = record.effectiveDate else { return "not stated" }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = TimeZone(secondsFromGMT: 0)!
        return date.formatted(style)
    }

    /// Warns where the usual deduction is higher than the treaty rate shown.
    private func rateNote(for code: String) -> String? {
        guard code.uppercased() == "NO" else { return nil }
        return "Norway usually deducts 25% unless treaty entitlement is documented before payment."
    }

    private func countryName(for code: String) -> String {
        let names: [String: String] = [
            "AU": "Australia",
            "CA": "Canada",
            "DE": "Germany",
            "FR": "France",
            "NO": "Norway",
            "US": "United States"
        ]
        return names[code.uppercased()] ?? code.uppercased()
    }

    @MainActor
    private func loadRates(forceRefresh: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            dataset = try await service.load(forceRefresh: forceRefresh)
            lastDownloaded = await service.lastDownloaded()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
