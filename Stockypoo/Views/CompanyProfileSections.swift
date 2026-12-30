import SwiftUI

enum CompanyProfileLoadState: Equatable {
    case idle, loading, notFound
    case loaded(CompanyProfileDetails)
    case failed(String)
}

/// Who the company is: description, facts, contacts and identifiers.
struct CompanyOverviewSections: View {
    let details: CompanyProfileDetails

    var body: some View {
        Section("About") {
            if let logo = details.logoURL {
                AsyncImage(url: logo) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Color.clear
                }
                .frame(height: 44)
                .accessibilityHidden(true)
            }
            if let text = details["description"] {
                DisclosureGroup("Description") { Text(text).font(.footnote) }
            }
            ProfileRow("Chief executive", details["ceo"])
            ProfileRow("Employees", details.decimal("full_time_employees")?.formatted())
            ProfileRow("Listed since", details["ipo_date"])
        }
        Section("Contact") {
            ProfileRow("Headquarters", details.headquarters)
            ProfileRow("Phone", details["phone"])
            if let website = details.websiteURL {
                Link("Visit website", destination: website)
            }
        }
        Section("Identifiers") {
            ProfileRow("ISIN", details["isin"])
            ProfileRow("CUSIP", details["cusip"])
            ProfileRow("CIK", details["cik"])
            ProfileRow("Listing", details["exchange_full_name"] ?? details["exchange"])
        }
    }
}

/// Provider market figures. These are a snapshot, not Stockypoo's prices.
struct CompanyFigureSections: View {
    let details: CompanyProfileDetails

    var body: some View {
        Section {
            ProfileRow("Price", amount("price"))
            ProfileRow("52-week range", details["price_range"])
            ProfileRow("Market value", marketValue)
            ProfileRow("Beta", details.decimal("beta")?.formatted())
            ProfileRow("Volume", details.decimal("volume")?.formatted(.number.notation(.compactName)))
            ProfileRow("Average volume", details.decimal("average_volume")?.formatted(.number.notation(.compactName)))
            ProfileRow("Last dividend", amount("last_dividend"))
        } header: {
            Text("Key figures")
        } footer: {
            Text("London Strategic Edge profile snapshot, updated \(details["updated_at"] ?? "on an unknown date"). It does not change your valuations.")
        }
        Section("Instrument") {
            ProfileRow("Actively trading", yesNo("is_actively_trading"))
            ProfileRow("ETF", yesNo("is_etf"))
            ProfileRow("Fund", yesNo("is_fund"))
            ProfileRow("ADR", yesNo("is_adr"))
        }
    }

    // The code is shown as sent, so pence (GBp) is never relabelled as pounds.
    private func amount(_ column: String) -> String? {
        details.decimal(column).map { "\($0.formatted()) \(details["currency"] ?? "")" }
    }

    // The unit of market value for pence listings is unconfirmed, so omit it.
    private var marketValue: String? {
        guard let value = details.decimal("market_cap") else { return nil }
        let text = value.formatted(.number.notation(.compactName))
        guard let currency = details["currency"], currency != "GBp" else { return text }
        return "\(text) \(currency)"
    }

    private func yesNo(_ column: String) -> String? {
        details.flag(column).map { $0 ? "Yes" : "No" }
    }
}

private struct ProfileRow: View {
    let title: String
    let value: String?

    init(_ title: String, _ value: String?) {
        self.title = title
        self.value = value
    }

    var body: some View {
        LabeledContent(title, value: value ?? "—")
    }
}
