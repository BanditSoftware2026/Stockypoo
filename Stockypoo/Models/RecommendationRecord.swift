import CoreData
import Foundation

/// Core Data persistence mapping for the local recommendation ledger.
extension RecommendationRecord {

    /// Creates a persistent record from a validated domain recommendation.
    func apply(_ recommendation: InvestmentRecommendation) throws {
        let encoder = JSONEncoder()
        setValue(recommendation.id, forKey: "id")
        setValue(recommendation.symbol, forKey: "symbol")
        setValue(recommendation.companyName, forKey: "companyName")
        setValue(recommendation.exchangeCode, forKey: "exchangeCode")
        setValue(recommendation.exchangeMIC, forKey: "exchangeMIC")
        setValue(recommendation.assetTypeRawValue, forKey: "assetTypeRawValue")
        setValue(recommendation.recommendationDate, forKey: "recommendationDate")
        setValue(NSDecimalNumber(decimal: recommendation.referencePrice), forKey: "referencePrice")
        setValue(recommendation.referencePriceCurrencyCode, forKey: "referencePriceCurrencyCode")
        setValue(recommendation.referencePriceObservedAt, forKey: "referencePriceObservedAt")
        setValue(recommendation.referencePriceSource, forKey: "referencePriceSource")
        setValue(recommendation.investmentHorizon, forKey: "investmentHorizon")
        setValue(recommendation.investmentThesis, forKey: "investmentThesis")
        setValue(try encoder.encode(recommendation.strengths), forKey: "strengthsData")
        setValue(try encoder.encode(recommendation.risks), forKey: "risksData")
        setValue(recommendation.valuationSummary, forKey: "valuationSummary")
        setValue(
            recommendation.targetPrice.map { NSDecimalNumber(decimal: $0) },
            forKey: "targetPrice"
        )
        setValue(recommendation.downsideScenario, forKey: "downsideScenario")
        setValue(try encoder.encode(recommendation.evidence), forKey: "evidenceData")
        setValue(recommendation.assessmentVersion, forKey: "assessmentVersion")
        setValue(recommendation.status.rawValue, forKey: "statusRawValue")
        setValue(try encoder.encode(recommendation.statusHistory), forKey: "statusHistoryData")
        setValue(recommendation.userNotes, forKey: "userNotes")
        setValue(recommendation.createdAt, forKey: "createdAt")
        setValue(recommendation.updatedAt, forKey: "updatedAt")
    }

    /// Reconstructs the domain value and rejects incomplete persisted records.
    func makeRecommendation() throws -> InvestmentRecommendation {
        let decoder = JSONDecoder()
        guard
            let id = value(forKey: "id") as? UUID,
            let symbol = value(forKey: "symbol") as? String,
            let companyName = value(forKey: "companyName") as? String,
            let exchangeCode = value(forKey: "exchangeCode") as? String,
            let assetType = value(forKey: "assetTypeRawValue") as? String,
            let recommendationDate = value(forKey: "recommendationDate") as? Date,
            let referencePrice = (value(forKey: "referencePrice") as? NSDecimalNumber)?.decimalValue,
            let currencyCode = value(forKey: "referencePriceCurrencyCode") as? String,
            let referencePriceObservedAt = value(forKey: "referencePriceObservedAt") as? Date,
            let referencePriceSource = value(forKey: "referencePriceSource") as? String,
            let investmentHorizon = value(forKey: "investmentHorizon") as? String,
            let investmentThesis = value(forKey: "investmentThesis") as? String,
            let strengthsData = value(forKey: "strengthsData") as? Data,
            let risksData = value(forKey: "risksData") as? Data,
            let valuationSummary = value(forKey: "valuationSummary") as? String,
            let evidenceData = value(forKey: "evidenceData") as? Data,
            let assessmentVersion = value(forKey: "assessmentVersion") as? String,
            let statusRawValue = value(forKey: "statusRawValue") as? String,
            let status = RecommendationStatus(rawValue: statusRawValue),
            let statusHistoryData = value(forKey: "statusHistoryData") as? Data,
            let createdAt = value(forKey: "createdAt") as? Date,
            let updatedAt = value(forKey: "updatedAt") as? Date
        else {
            throw InvestmentRecommendationError.corruptStoredRecommendation
        }

        do {
            return InvestmentRecommendation(
                id: id,
                symbol: symbol,
                companyName: companyName,
                exchangeCode: exchangeCode,
                exchangeMIC: value(forKey: "exchangeMIC") as? String,
                assetTypeRawValue: assetType,
                recommendationDate: recommendationDate,
                referencePrice: referencePrice,
                referencePriceCurrencyCode: currencyCode,
                referencePriceObservedAt: referencePriceObservedAt,
                referencePriceSource: referencePriceSource,
                investmentHorizon: investmentHorizon,
                investmentThesis: investmentThesis,
                strengths: try decoder.decode([String].self, from: strengthsData),
                risks: try decoder.decode([String].self, from: risksData),
                valuationSummary: valuationSummary,
                targetPrice: (value(forKey: "targetPrice") as? NSDecimalNumber)?.decimalValue,
                downsideScenario: value(forKey: "downsideScenario") as? String,
                evidence: try decoder.decode([RecommendationEvidence].self, from: evidenceData),
                assessmentVersion: assessmentVersion,
                status: status,
                statusHistory: try decoder.decode([RecommendationStatusEvent].self, from: statusHistoryData),
                userNotes: value(forKey: "userNotes") as? String,
                createdAt: createdAt,
                updatedAt: updatedAt
            )
        } catch {
            throw InvestmentRecommendationError.corruptStoredRecommendation
        }
    }
}
