import CoreData
import Foundation

/// Coordinates validation and persistence for investment recommendations.
struct InvestmentRecommendationService {

    let context: NSManagedObjectContext

    /// Saves a new recommendation without creating or changing a holding.
    func save(
        _ draft: InvestmentRecommendationDraft,
        at date: Date = Date()
    ) throws -> InvestmentRecommendation {
        let normalizedDraft = try validated(draft)
        let loader = InvestmentRecommendationDataLoader(context: context)

        if let existing = try loader.activeRecommendation(
            symbol: normalizedDraft.symbol,
            exchangeCode: normalizedDraft.exchangeCode
        ) {
            guard let existingID = existing.value(forKey: "id") as? UUID else {
                throw InvestmentRecommendationError.corruptStoredRecommendation
            }
            throw InvestmentRecommendationError.duplicateActiveRecommendation(
                existingID: existingID
            )
        }

        let recommendation = InvestmentRecommendation(
            id: UUID(),
            symbol: normalizedDraft.symbol,
            companyName: normalizedDraft.companyName,
            exchangeCode: normalizedDraft.exchangeCode,
            exchangeMIC: normalizedDraft.exchangeMIC,
            assetTypeRawValue: normalizedDraft.assetTypeRawValue,
            recommendationDate: date,
            referencePrice: normalizedDraft.referencePrice,
            referencePriceCurrencyCode: normalizedDraft.referencePriceCurrencyCode,
            referencePriceObservedAt: normalizedDraft.referencePriceObservedAt,
            referencePriceSource: normalizedDraft.referencePriceSource,
            investmentHorizon: normalizedDraft.investmentHorizon,
            investmentThesis: normalizedDraft.investmentThesis,
            strengths: normalizedDraft.strengths,
            risks: normalizedDraft.risks,
            valuationSummary: normalizedDraft.valuationSummary,
            targetPrice: normalizedDraft.targetPrice,
            downsideScenario: normalizedDraft.downsideScenario,
            evidence: normalizedDraft.evidence,
            assessmentVersion: normalizedDraft.assessmentVersion,
            status: .saved,
            statusHistory: [
                RecommendationStatusEvent(fromStatus: nil, toStatus: .saved, changedAt: date)
            ],
            userNotes: nil,
            createdAt: date,
            updatedAt: date
        )

        let record = RecommendationRecord(context: context)
        try record.apply(recommendation)
        try context.save()
        return recommendation
    }

    /// Changes only the recommendation lifecycle state.
    func updateStatus(
        recommendationID: UUID,
        to newStatus: RecommendationStatus,
        at date: Date = Date()
    ) throws -> InvestmentRecommendation {
        let loader = InvestmentRecommendationDataLoader(context: context)
        guard let record = try loader.recommendation(withID: recommendationID) else {
            throw InvestmentRecommendationError.recommendationNotFound
        }

        let current = try record.makeRecommendation()
        guard current.status.canTransition(to: newStatus) else {
            throw InvestmentRecommendationError.invalidStatusTransition(
                from: current.status,
                to: newStatus
            )
        }

        var updated = current
        updated.status = newStatus
        updated.statusHistory.append(
            RecommendationStatusEvent(fromStatus: current.status, toStatus: newStatus, changedAt: date)
        )
        updated.updatedAt = date
        try record.apply(updated)
        try context.save()
        return updated
    }

    /// Updates user notes without changing the original research evidence.
    func updateNotes(
        recommendationID: UUID,
        notes: String?,
        at date: Date = Date()
    ) throws -> InvestmentRecommendation {
        let loader = InvestmentRecommendationDataLoader(context: context)
        guard let record = try loader.recommendation(withID: recommendationID) else {
            throw InvestmentRecommendationError.recommendationNotFound
        }

        var updated = try record.makeRecommendation()
        updated.userNotes = Self.cleaned(notes)
        updated.updatedAt = date
        try record.apply(updated)
        try context.save()
        return updated
    }

    /// Normalises identity fields and validates the evidence before persistence.
    private func validated(
        _ draft: InvestmentRecommendationDraft
    ) throws -> InvestmentRecommendationDraft {
        let symbol = draft.symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let companyName = draft.companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let exchangeCode = draft.exchangeCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let currencyCode = draft.referencePriceCurrencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        try Self.requireValue(symbol, field: "Symbol")
        try Self.requireValue(companyName, field: "Company name")
        try Self.requireValue(exchangeCode, field: "Exchange")
        let assetType = draft.assetTypeRawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard InvestmentRecommendationAssetType(rawValue: assetType) != nil else {
            throw InvestmentRecommendationError.missingRequiredField("Supported asset type")
        }
        try Self.requireValue(draft.referencePriceSource, field: "Reference price source")
        try Self.requireValue(draft.investmentHorizon, field: "Investment horizon")
        try Self.requireValue(draft.investmentThesis, field: "Investment thesis")
        try Self.requireValue(draft.valuationSummary, field: "Valuation summary")
        try Self.requireValue(draft.assessmentVersion, field: "Assessment version")

        guard draft.referencePrice > .zero else {
            throw InvestmentRecommendationError.invalidReferencePrice
        }
        if let targetPrice = draft.targetPrice, targetPrice <= .zero {
            throw InvestmentRecommendationError.invalidTargetPrice
        }
        guard currencyCode.count == 3,
              currencyCode.unicodeScalars.allSatisfy({ CharacterSet.uppercaseLetters.contains($0) }) else {
            throw InvestmentRecommendationError.invalidCurrencyCode
        }
        guard !draft.evidence.isEmpty else {
            throw InvestmentRecommendationError.missingEvidence
        }
        for evidence in draft.evidence {
            try Self.requireValue(evidence.title, field: "Evidence title")
            try Self.requireValue(evidence.sourceType, field: "Evidence source type")
            try Self.requireValue(evidence.supportedClaim, field: "Evidence claim")
        }

        return InvestmentRecommendationDraft(
            symbol: symbol,
            companyName: companyName,
            exchangeCode: exchangeCode,
            exchangeMIC: Self.cleaned(draft.exchangeMIC),
            assetTypeRawValue: assetType,
            referencePrice: draft.referencePrice,
            referencePriceCurrencyCode: currencyCode,
            referencePriceObservedAt: draft.referencePriceObservedAt,
            referencePriceSource: draft.referencePriceSource.trimmingCharacters(in: .whitespacesAndNewlines),
            investmentHorizon: draft.investmentHorizon.trimmingCharacters(in: .whitespacesAndNewlines),
            investmentThesis: draft.investmentThesis.trimmingCharacters(in: .whitespacesAndNewlines),
            strengths: draft.strengths.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            risks: draft.risks.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            valuationSummary: draft.valuationSummary.trimmingCharacters(in: .whitespacesAndNewlines),
            targetPrice: draft.targetPrice,
            downsideScenario: Self.cleaned(draft.downsideScenario),
            evidence: draft.evidence,
            assessmentVersion: draft.assessmentVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Rejects blank required strings after trimming whitespace.
    private static func requireValue(_ value: String, field: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw InvestmentRecommendationError.missingRequiredField(field)
        }
    }

    /// Converts blank optional strings to nil.
    private static func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}
