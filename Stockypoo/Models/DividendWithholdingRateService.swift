import Foundation

enum DividendWithholdingRateServiceError: Error, LocalizedError {
    case invalidResponse
    case unsupportedDataset
    case invalidRecord(String)
    case unavailable

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "The dividend withholding data server returned an invalid response."
        case .unsupportedDataset:
            return "The dividend withholding data has an unsupported format or scope."
        case .invalidRecord(let country):
            return "The dividend withholding data contains an invalid rate for \(country)."
        case .unavailable:
            return "Dividend withholding data is not available and no cached copy exists."
        }
    }
}

/// Downloads and caches the centrally maintained treaty dataset.
///
/// This service is read-only: it only downloads the published JSON and writes
/// a private cache in the app's Caches directory. It never writes to GitHub.
actor DividendWithholdingRateService {
    static let publishedURL = URL(
        string: "https://raw.githubusercontent.com/BanditSoftware2026/Stockypoo/main/TaxData/dividend-withholding-rates.json"
    )!

    private let session: URLSession
    private let cacheURL: URL
    private let maximumCacheAge: TimeInterval
    private let decoder = JSONDecoder()

    init(
        session: URLSession = .shared,
        cacheURL: URL? = nil,
        maximumCacheAge: TimeInterval = 24 * 60 * 60
    ) {
        self.session = session
        self.maximumCacheAge = maximumCacheAge

        if let cacheURL {
            self.cacheURL = cacheURL
        } else {
            let cachesDirectory = FileManager.default.urls(
                for: .cachesDirectory,
                in: .userDomainMask
            )[0]
            self.cacheURL = cachesDirectory.appendingPathComponent(
                "DividendWithholdingRates.json"
            )
        }
    }

    /// Returns a fresh dataset when possible, falling back to a valid cached copy.
    func load(forceRefresh: Bool = false) async throws -> DividendWithholdingRateDataset {
        if !forceRefresh,
           let cached = loadCachedDataset(),
           cacheIsFresh {
            return cached
        }

        do {
            var request = URLRequest(url: Self.publishedURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 20

            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode) else {
                throw DividendWithholdingRateServiceError.invalidResponse
            }

            let dataset = try decoder.decode(DividendWithholdingRateDataset.self, from: data)
            try validate(dataset)
            try data.write(to: cacheURL, options: .atomic)
            return dataset
        } catch {
            if let cached = loadCachedDataset() {
                return cached
            }
            throw error
        }
    }

    /// When the cached copy was last downloaded successfully.
    func lastDownloaded() -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: cacheURL.path)
        return attributes?[.modificationDate] as? Date
    }

    private var cacheIsFresh: Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(
            atPath: cacheURL.path
        ),
        let modifiedAt = attributes[.modificationDate] as? Date else {
            return false
        }

        return Date().timeIntervalSince(modifiedAt) < maximumCacheAge
    }

    private func loadCachedDataset() -> DividendWithholdingRateDataset? {
        guard let data = try? Data(contentsOf: cacheURL),
              let dataset = try? decoder.decode(
                DividendWithholdingRateDataset.self,
                from: data
              ),
              (try? validate(dataset)) != nil else {
            return nil
        }

        return dataset
    }

    private func validate(_ dataset: DividendWithholdingRateDataset) throws {
        guard dataset.schemaVersion == 1,
              dataset.investorResidenceCountry == "GB",
              dataset.incomeType == "dividend",
              dataset.rateBasis == "ukTreatyPortfolioMaximum" else {
            throw DividendWithholdingRateServiceError.unsupportedDataset
        }

        var seenCountries = Set<String>()
        for record in dataset.records {
            let country = record.sourceCountry.uppercased()
            guard country.count == 2,
                  seenCountries.insert(country).inserted,
                  (Decimal.zero...Decimal(1)).contains(record.treatyRate),
                  record.effectiveFrom == nil || record.effectiveDate != nil else {
                throw DividendWithholdingRateServiceError.invalidRecord(
                    record.sourceCountry
                )
            }
        }
    }
}
