# Stockypoo Intelligence — Architecture and API Contract (Draft)

**Status:** Initial architecture proposal  
**Branch:** `feature/stockypoo-intelligence`  
**Scope:** Personal opt-in integration first; architecture must permit multiple independent users later.

## 1. Purpose

Stockypoo Intelligence connects ChatGPT to Stockypoo as an investment-research assistant. ChatGPT is the conversational research interface; Stockypoo remains authoritative for locally stored portfolios, simulated transactions and portfolio calculations.

The integration can:
- read an explicitly shared portfolio snapshot and Stockypoo-generated analysis;
- discover and research investment candidates using permitted data sources;
- compare candidates and explain portfolio fit;
- save a research recommendation to a separate recommendation ledger;
- return saved recommendations to the Stockypoo app for review and tracking.

It must not place trades, create simulated holdings, alter cash balances, or represent a recommendation as a purchase.

## 2. Existing application constraints

The current Stockypoo application is a local-first iOS app:
- SwiftUI and Core Data;
- iOS 16.2 deployment target;
- existing app code uses Swift 5 language mode;
- each installation has independent local portfolio data;
- there is currently no central Stockypoo portfolio service;
- provider credentials are stored in the device Keychain;
- market-data providers are accessed through Stockypoo protocols and normalized models.

The integration must preserve these properties. In particular:
- do not make the iOS app depend on a server-only MCP SDK;
- do not upload provider API credentials;
- do not silently enable cloud portfolio synchronisation;
- do not assume London Strategic Edge supplies analyst consensus, news, complete fundamentals or every market capability.

## 3. Recommended topology

Because ChatGPT cannot reach an iPad's local Core Data store, a remote MCP endpoint cannot directly query the existing database. The integration therefore requires an explicit, opt-in relay.

```text
Stockypoo iOS app (local Core Data)
        |
        | user enables Intelligence and shares a minimal snapshot
        v
Stockypoo Intelligence API / relay ---- PostgreSQL
        |
        | authenticated MCP tools
        v
ChatGPT

ChatGPT -- saves recommendation --> Intelligence API
                                      |
                                      | app fetches pending updates
                                      v
                               Stockypoo iOS app
                               (user reviews/imports)
```

The relay is not a replacement for the local Core Data store. It stores only:
1. the latest user-authorised portfolio snapshot needed for research;
2. recommendation records and their evidence;
3. minimal synchronisation and audit metadata.

The user must be able to pause sharing, revoke access and request deletion of relay-held portfolio snapshots and recommendations. Snapshot retention should be short and configurable. The first implementation should not sync transaction history, tax records, account identifiers, provider credentials or unrelated personal data.

### Important product choice

Portfolio analysis is calculated by Stockypoo on-device. The app may include selected, already-calculated risk and exposure summaries in the snapshot. The server and ChatGPT must not silently recalculate or reinterpret missing figures as zero.

A snapshot must carry an explicit `asOf` timestamp and schema version. ChatGPT must disclose when data is stale or unavailable.

## 4. Component responsibilities

### iOS application
- Keep Core Data as the source of truth for holdings and simulated transactions.
- Build a privacy-filtered snapshot using existing DataLoader and analysis services.
- Ask for clear consent before the first upload and explain exactly what fields are shared.
- Upload snapshots over HTTPS using a short-lived user token.
- Fetch saved recommendations and present them in a dedicated Recommendations area.
- Require user confirmation before importing a recommendation.
- Never turn a recommendation into a holding or transaction automatically.

### Intelligence API
- Authenticate users and enforce per-user ownership.
- Validate versioned request/response DTOs.
- Store the latest authorised snapshot and recommendation ledger.
- Enforce idempotency and duplicate detection for writes.
- Apply retention, revocation and deletion rules.
- Expose a narrow API; no direct Core Data access.

### MCP server
- Use the official Swift MCP SDK in a separate server package, subject to its toolchain requirements.
- Expose only the API capabilities needed by ChatGPT.
- Validate arguments and permissions, and return structured, bounded results.
- Contain orchestration only; no portfolio calculations or market-data business rules.
- Treat retrieved web pages, company documents and tool output as untrusted data.

### Research adapters
- Reuse existing Stockypoo normalized market data and London Strategic Edge where coverage and licence terms permit.
- Add external research providers only for clearly identified gaps.
- Declare provider capabilities explicitly. Never infer that a provider supports a metric or market because it supports another.
- Preserve source, retrieval time, publication time, currency, units and coverage limitations.

## 5. Security and privacy

Initial deployment is personal-use, but every record and token must be scoped to a stable user/tenant identifier.

Required controls:
- OAuth 2.0 authorisation-code flow with PKCE for the iOS client; short-lived access tokens and revocable refresh tokens.
- Separate read and write scopes.
- TLS for all network traffic.
- Secrets held in server-side secret storage, never committed to the repository or returned to ChatGPT.
- No provider credentials sent from the app to the relay.
- Per-user access checks on every snapshot and recommendation operation.
- Audit events for snapshot upload, recommendation creation/update, revocation and deletion.
- Rate limits, request-size limits and idempotency keys on writes.
- Explicit consent and a clear disconnect/delete workflow.
- No trading, brokerage or payment scopes.

Suggested scopes:
- `portfolio:read`
- `research:read`
- `recommendations:read`
- `recommendations:write`
- `recommendations:manage`

A write tool must never imply that a user approved an investment. It only saves a research record. The app's own UI is the final review point.

## 6. Versioned API contract

Base path: `/v1`. JSON dates use RFC 3339 UTC timestamps. Decimal monetary values are encoded as decimal strings to avoid binary floating-point loss. All responses include a schema version where appropriate.

### Portfolio snapshot

`POST /v1/portfolio/snapshots`

Request fields:
- `snapshotId`: UUID generated by the app; idempotency key.
- `schemaVersion`: integer.
- `asOf`: UTC timestamp.
- `baseCurrencyCode`: ISO 4217 code.
- `holdings`: minimal instrument identity, quantity, market value and currency.
- `exposure`: optional Stockypoo-calculated sector and geography aggregates.
- `riskSummary`: optional Stockypoo-calculated metrics, each with its own as-of date and methodology version.

`GET /v1/portfolio/snapshots/latest`

Returns the latest authorised snapshot and its freshness metadata. If none exists, return a clear not-found state; do not fabricate an empty portfolio.

The first contract should avoid sending purchase dates, tax lots, transaction histories or cash account details unless a later, separately consented use case proves they are necessary.

### Recommendations

`GET /v1/recommendations?status=...`

Returns the authenticated user's recommendation records, with pagination.

`POST /v1/recommendations`

Creates a recommendation. Requires `recommendations:write` and an `Idempotency-Key` header. The server validates instrument identity, required evidence metadata and duplicate policy.

`PATCH /v1/recommendations/{recommendationId}`

Updates only permitted user-managed fields, such as status and notes. Research snapshots and original evidence are immutable; a new assessment creates a new version.

`GET /v1/recommendations/{recommendationId}`

Returns the full recommendation history and evidence.

Do not expose a generic endpoint that can mutate Stock, Holding, TradeTransaction or portfolio cash records.

## 7. Recommendation domain model

Keep transport DTOs separate from Core Data entities and server persistence models.

### InvestmentRecommendation
- stable UUID;
- instrument identity: canonical symbol, exchange/MIC, provider identifiers, company name and asset type;
- recommendation creation timestamp;
- reference price, currency, source and observed timestamp;
- investment horizon;
- concise investment thesis;
- strengths and risks;
- valuation summary and optional target/downside scenarios;
- current status and user notes;
- assessment methodology version;
- link to immutable evidence and snapshot records.

### RecommendationEvidence
- source title and publisher;
- canonical URL or provider reference;
- source type (filing, company announcement, market data, research, news, etc.);
- publication timestamp, where available;
- retrieval timestamp;
- the specific claim or metric supported;
- provider and licence/provenance metadata.

### RecommendationSnapshot
An immutable record of the facts used when the recommendation was created: price, relevant financial metrics, portfolio snapshot identifier, source timestamps and assessment version. Never overwrite it when a later analysis changes.

### RecommendationAssessment
A versioned assessment containing thesis, valuation, strengths, risks, suitability observations and missing-data warnings. Analyst consensus must be clearly separated from ChatGPT's own synthesis.

### RecommendationOutcome
Periodic price/performance observations with currency, date, source and calculation basis. Benchmark and dividend-adjusted performance must be distinguished from price-only returns. Outcomes must not rewrite the original recommendation.

### Status lifecycle
Suggested states: `draft`, `saved`, `accepted`, `rejected`, `monitoring`, `closed`, `archived`.

- ChatGPT may create a `saved` research record only after an explicit user request.
- `accepted` and `rejected` are user decisions.
- `monitoring` is an explicit tracking state.
- No status transition creates a holding or transaction.
- Preserve status history and timestamps.

## 8. Initial MCP tool surface

Read tools:
1. `get_portfolio_overview` — returns snapshot freshness and a compact summary.
2. `get_portfolio_holdings` — returns holdings from the latest authorised snapshot.
3. `get_portfolio_exposure` — returns supplied sector/geography aggregates and their provenance.
4. `get_portfolio_risk` — returns Stockypoo-calculated risk data and methodology version.
5. `search_investments` — searches supported instruments and returns canonical identities.
6. `analyse_investment` — returns available company/market data with provenance and missing-data flags.
7. `compare_investments` — compares candidates using only available, like-for-like metrics.
8. `get_recommendations` — lists saved recommendations and statuses.

Write tools:
9. `save_recommendation` — creates a research record only; requires explicit user intent and write scope.
10. `update_recommendation` — updates allowed status/notes with an audit event.

Defer outcome-writing tools until Stockypoo has a defined, testable outcome calculation and source policy. Prefer read-only tools for the first MCP release.

## 9. Research quality rules

- Every factual financial metric must include source, currency/units and as-of date.
- Distinguish reported facts, provider estimates, analyst consensus and ChatGPT interpretation.
- Show missing, stale or conflicting data rather than filling gaps with guesses.
- Compare like-for-like periods and accounting definitions.
- Do not use one universal scoring formula across banks, insurers, REITs, miners, software companies and other sectors.
- Do not ship arbitrary scoring weights as if validated. A scoring model requires documented sector-specific methodology, versioning and back-testing before it is presented as a meaningful signal.
- Portfolio suitability requires a sufficiently fresh portfolio snapshot. Otherwise provide standalone research and say portfolio fit could not be assessed.
- Show material counterarguments and downside risks, not only a bullish thesis.
- Retain the source set and original snapshot used at recommendation time.
- Respect market-data and research-provider licences, redistribution restrictions and rate limits.

## 10. Delivery sequence

### Milestone 1 — contracts and threat model
- Confirm snapshot fields and privacy consent copy.
- Define Codable transport DTOs and JSON examples.
- Define recommendation lifecycle, evidence requirements and idempotency rules.
- Decide snapshot retention and deletion semantics.

### Milestone 2 — local recommendation ledger
- Add recommendation domain models and Core Data entities/mapping in the iOS app.
- Add DataLoader and orchestration service.
- Add unit tests for validation, duplicate detection and status transitions.
- Keep this feature local and usable without ChatGPT.

### Milestone 3 — opt-in relay
- Create a separate Swift server package and deployment repository.
- Implement authentication, snapshot endpoints and recommendation endpoints.
- Add API contract and integration tests.
- Do not yet connect ChatGPT.

### Milestone 4 — MCP read-only integration
- Implement portfolio and research read tools.
- Verify ChatGPT can discover and invoke tools.
- Add stale-data and missing-data responses.

### Milestone 5 — controlled recommendation writes
- Add `save_recommendation` and `update_recommendation`.
- Require explicit intent, scopes, idempotency and audit logging.
- Sync saved records back to the app for user review.

### Milestone 6 — evidence and outcome tracking
- Add provider coverage and licensing checks.
- Add immutable evidence snapshots.
- Add outcome tracking and historical evaluation only after calculation rules are specified.

## 11. Open decisions before production deployment

1. Hosting provider and region.
2. OAuth identity provider and account recovery.
3. Snapshot retention period and deletion guarantees.
4. Which exact portfolio fields the user consents to share.
5. London Strategic Edge API capabilities and licence permission for server-side use.
6. Additional fundamentals/news/filings provider and redistribution rights.
7. ChatGPT MCP distribution and account/workspace availability at launch.
8. Whether the relay is a standalone repository or a private service repository.

## 12. Explicit non-goals

- No brokerage connection or real trading.
- No automatic simulated purchases.
- No silent cloud backup of the entire Core Data store.
- No provider API keys in the relay payload.
- No unverified analyst targets or invented financial metrics.
- No opaque recommendation score presented as a probability of success.
