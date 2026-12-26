import Foundation
import XCTest
@testable import Stockypoo

final class DividendWithholdingRateModelsTests: XCTestCase {
    func testDecodesPublishedDatasetAndFindsOnlyVerifiedTreatyRates() throws {
        let json = """
        {
          "schemaVersion": 1,
          "investorResidenceCountry": "GB",
          "incomeType": "dividend",
          "rateBasis": "ukTreatyPortfolioMaximum",
          "description": "Treaty ceiling.",
          "generatedAt": "2026-12-22",
          "sourceAuthority": "HM Revenue & Customs",
          "records": [
            {
              "sourceCountry": "US",
              "treatyRate": 0.15,
              "article": "10",
              "hmrcManualReference": "DT19852",
              "sourceURL": "https://www.gov.uk/example",
              "treatyTextURL": "https://www.gov.uk/example-treaty",
              "reviewStatus": "verified"
            },
            {
              "sourceCountry": "CA",
              "treatyRate": 0.15,
              "article": "10",
              "reviewStatus": "reviewRequired"
            }
          ]
        }
        """.data(using: .utf8)!

        let dataset = try JSONDecoder().decode(
            DividendWithholdingRateDataset.self,
            from: json
        )

        XCTAssertEqual(dataset.verifiedTreatyRate(for: "us"), Decimal(string: "0.15"))
        XCTAssertNil(dataset.verifiedTreatyRate(for: "CA"))
        XCTAssertNil(dataset.verifiedTreatyRate(for: "GB"))
        XCTAssertNil(dataset.verifiedTreatyRate(for: ""))
    }

    func testPublishedFileEstimatesNorwegianDividendsAtTreatyRate() throws {
        let fileURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("TaxData/dividend-withholding-rates.json")
        let dataset = try JSONDecoder().decode(
            DividendWithholdingRateDataset.self,
            from: Data(contentsOf: fileURL)
        )
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        var input = DividendWithholdingInput(
            countryCode: "NO",
            grossAmount: 100,
            actualWithholding: nil,
            frankedFraction: nil,
            isSpecialDistribution: false,
            isKnownADR: false
        )
        input.paymentDate = try XCTUnwrap(formatter.date(from: "2014-01-01"))

        XCTAssertEqual(
            DividendWithholdingCalculator().calculate(input, using: dataset),
            .estimate(
                DividendWithholdingEstimate(
                    rate: try XCTUnwrap(Decimal(string: "0.15")),
                    amount: 15,
                    countryCode: "NO",
                    datasetVersion: dataset.generatedAt
                )
            )
        )
    }
}
