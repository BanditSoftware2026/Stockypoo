import Foundation

/// The company profile shown on the catalogue detail screen. Fetched on
/// demand and not stored, so it is only as recent as `updatedAt`.
struct CompanyProfileDetails: Equatable {
    /// Non-blank provider values keyed by column name.
    let values: [String: String]

    subscript(_ column: String) -> String? { values[column] }

    func decimal(_ column: String) -> Decimal? {
        values[column].flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }
    }

    func flag(_ column: String) -> Bool? {
        decimal(column).map { $0 != 0 }
    }

    var headquarters: String? {
        let parts = ["address", "city", "state", "zip", "country"].compactMap { values[$0] }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    var websiteURL: URL? { webURL("website") }
    var logoURL: URL? { webURL("image_url_light") }

    private func webURL(_ column: String) -> URL? {
        guard let url = values[column].flatMap(URL.init(string:)),
              url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }

    /// Parses a /v3/reference/preview company profile response.
    static func parse(_ data: Data) throws -> CompanyProfileDetails? {
        struct Preview: Decodable { let rows: [[String: Scalar]] }

        let preview: Preview
        do {
            preview = try JSONDecoder().decode(Preview.self, from: data)
        } catch {
            throw LondonStrategicEdgeError.invalidResponse
        }
        guard let row = preview.rows.first else { return nil }
        return CompanyProfileDetails(
            values: row.compactMapValues { StockClassification.cleaned($0.text) }
        )
    }

    /// Accepts text, numbers or null, so one odd column cannot fail the row.
    private struct Scalar: Decodable {
        let text: String?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self) {
                text = string
            } else if let number = try? container.decode(Decimal.self) {
                text = "\(number)"
            } else {
                text = nil
            }
        }
    }
}
