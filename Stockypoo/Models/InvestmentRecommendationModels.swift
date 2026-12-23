import Foundation

/// Supported instrument types stored with a research recommendation.
enum InvestmentRecommendationAssetType: String, CaseIterable, Codable {
    case stock
    case etf
    case fund
    case other
}

/// Lifecycle states for a research recommendation.
/// These states never create or modify an investment holding.
enum RecommendationStatus: String, CaseIterable, Codable {
    case draft
    case saved
    case accepted
    case rejected
    case monitoring
    case closed
    case archived

    /// Returns whether a user-requested status change is valid.
    func canTransition(to next: RecommendationStatus) -> Bool {
        guard self != next else { return false }

        switch self {
        case .draft:
            return next == .saved || next == .archived
        case .saved:
            return next == .accepted || next == .rejected
                || next == .monitoring || next == .closed || next == .archived
        case .accepted:
            return next == .monitoring || next == .closed || next == .archived
        case .rejected:
            return next == .archived
        case .monitoring:
            return next == .accepted || next == .closed || next == .archived
        case .closed:
            return next == .monitoring || next == .archived
        case .archived:
            return false
        }
    }

    var isActiveForDuplicateChecking: Bool {
        switch self {
        case .draft, .saved, .accepted, .monitoring:
            return true
        case .rejected, .closed, .archived:
            return false
        }
    }
}

/// One immutable lifecycle transition for a recommendation.
struct RecommendationStatusEvent: Codable, Equatable, Identifiable {
    let id: UUID
    let fromStatus: RecommendationStatus?
    let toStatus: RecommendationStatus
    let changedAt: Date

    init(
        id: UUID = UUID(),
        fromStatus: RecommendationStatus?,
        toStatus: RecommendationStatus,
        changedAt: Date
    ) {
        self.id = id
        self.fromStatus = fromStatus
        self.toStatus = toStatus
        self.changedAt = changedAt
    }
}

/// Provenance for one item of evidence supporting a recommendation.
struct RecommendationEvidence: Codable, Equatable, Identifiable {
    let id: UUID
    let title: String
    let publisher: String?
    let url: String?
    let sourceType: String
    let publishedAt: Date?
    let retrievedAt: Date
    let provider: String?
    let supportedClaim: String

    init(
        id: UUID = UUID(),
        title: String,
        publisher: String? = nil,
        url: String? = nil,
        sourceType: String,
        publishedAt: Date? = nil,
        retrievedAt: Date,
        provider: String? = nil,
        supportedClaim: String
    ) {
        self.id = id
        self.title = title
        self.publisher = publisher
        self.url = url
        self.sourceType = sourceType
        self.publishedAt = publishedAt
        self.retrievedAt = retrievedAt
        self.provider = provider
        self.supportedClaim = supportedClaim
    }
}

/// A validated, user-reviewable investment research recommendation.
struct InvestmentRecommendation: Codable, Equatable, Identifiable {
    let id: UUID
    let symbol: String
    let companyName: String
    let exchangeCode: String
    let exchangeMIC: String?
    let assetTypeRawValue: String
    let recommendationDate: Date
    let referencePrice: Decimal
    let referencePriceCurrencyCode: String
    let referencePriceObservedAt: Date
    let referencePriceSource: String
    let investmentHorizon: String
    let investmentThesis: String
    let strengths: [String]
    let risks: [String]
    let valuationSummary: String
    let targetPrice: Decimal?
    let downsideScenario: String?
    let evidence: [RecommendationEvidence]
    let assessmentVersion: String
    var status: RecommendationStatus
    var statusHistory: [RecommendationStatusEvent]
    var userNotes: String?
    let createdAt: Date
    var updatedAt: Date
}

/// Input supplied when saving a new recommendation.
struct InvestmentRecommendationDraft {
    let symbol: String
    let companyName: String
    let exchangeCode: String
    let exchangeMIC: String?
    let assetTypeRawValue: String
    let referencePrice: Decimal
    let referencePriceCurrencyCode: String
    let referencePriceObservedAt: Date
    let referencePriceSource: String
    let investmentHorizon: String
    let investmentThesis: String
    let strengths: [String]
    let risks: [String]
    let valuationSummary: String
    let targetPrice: Decimal?
    let downsideScenario: String?
    let evidence: [RecommendationEvidence]
    let assessmentVersion: String
}

/// Errors raised before a recommendation is persisted.
enum InvestmentRecommendationError: Error, LocalizedError, Equatable {
    case missingRequiredField(String)
    case invalidReferencePrice
    case invalidTargetPrice
    case invalidCurrencyCode
    case missingEvidence
    case duplicateActiveRecommendation(existingID: UUID)
    case recommendationNotFound
    case invalidStatusTransition(from: RecommendationStatus, to: RecommendationStatus)
    case corruptStoredRecommendation

    var errorDescription: String? {
        switch self {
        case .missingRequiredField(let field):
            return "\(field) is required."
        case .invalidReferencePrice:
            return "The reference price must be greater than zero."
        case .invalidTargetPrice:
            return "The target price must be greater than zero."
        case .invalidCurrencyCode:
            return "The reference price currency must be a three-letter ISO currency code."
        case .missingEvidence:
            return "At least one supporting evidence item is required."
        case .duplicateActiveRecommendation:
            return "An active recommendation already exists for this instrument."
        case .recommendationNotFound:
            return "The recommendation could not be found."
        case .invalidStatusTransition(let from, let to):
            return "A recommendation cannot move from \(from.rawValue) to \(to.rawValue)."
        case .corruptStoredRecommendation:
            return "The saved recommendation contains invalid or incomplete data."
        }
    }
}
