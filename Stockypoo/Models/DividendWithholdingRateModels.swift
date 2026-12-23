import Foundation

/// Published UK-treaty withholding data for ordinary portfolio dividends.
struct DividendWithholdingRateDataset: Decodable {
    let schemaVersion: Int
    let investorResidenceCountry: String
    let incomeType: String
    let rateBasis: String
    let description: String
    let generatedAt: String
    let sourceAuthority: String
    let records: [DividendWithholdingRateRecord]

    func verifiedTreatyRate(for sourceCountry: String) -> Decimal? {
        let country = sourceCountry.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !country.isEmpty else { return nil }

        return records.first {
            $0.sourceCountry.uppercased() == country
                && $0.reviewStatus == "verified"
        }?.treatyRate
    }
}

/// One source-country treaty rate and its HMRC provenance.
struct DividendWithholdingRateRecord: Decodable {
    let sourceCountry: String
    let treatyRate: Decimal
    let article: String?
    let hmrcManualReference: String?
    let sourceURL: URL?
    let treatyTextURL: URL?
    let detailSourceURL: URL?
    let reviewStatus: String
    /// Date (yyyy-MM-dd) from which these treaty terms apply to tax withheld at source.
    var effectiveFrom: String? = nil

    var effectiveDate: Date? {
        guard let effectiveFrom else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter.date(from: effectiveFrom)
    }
}
