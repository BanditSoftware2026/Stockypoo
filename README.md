# Stockypoo

**A pretend investment portfolio simulator from Bandit Software.**

Stockypoo is an educational investment simulator for iPhone and iPad. It is being developed to let a small group of invited users explore investing, portfolio management and the effects of market movements using real-world market data.

All investing inside Stockypoo is simulated. It does not place real trades, hold real money, connect to a brokerage account or provide investment advice.

> **Development status:** Active development. Features are being added incrementally. This README describes the project's intended behaviour and current technical foundations; not every planned workflow is necessarily complete in every build.

---

## Contents

- [Project goals](#project-goals)
- [What Stockypoo is](#what-stockypoo-is)
- [Core simulation principles](#core-simulation-principles)
- [Portfolio and investment concepts](#portfolio-and-investment-concepts)
- [Market data](#market-data)
- [Provider independence](#provider-independence)
- [Security and privacy](#security-and-privacy)
- [Application architecture](#application-architecture)
- [Technology stack](#technology-stack)
- [Data model overview](#data-model-overview)
- [Currency and tax simulation](#currency-and-tax-simulation)
- [Development environment](#development-environment)
- [Building the app](#building-the-app)
- [Testing and development approach](#testing-and-development-approach)
- [Distribution](#distribution)
- [Current limitations](#current-limitations)
- [Roadmap](#roadmap)
- [Project structure](#project-structure)
- [Disclaimer](#disclaimer)

---

## Project goals

Stockypoo aims to make the experience of managing an investment portfolio approachable and enjoyable without risking real money.

The project has several guiding goals:

1. **A credible simulation.** Use genuine market prices and historical data where available, while keeping financial rules understandable and configurable.
2. **No real-world financial risk.** Every portfolio, purchase, sale, fee, dividend and tax entry is simulated.
3. **Personal portfolios.** Each user has their own independent installation and local data.
4. **Provider flexibility.** Market-data services should be replaceable without rewriting the investment engine.
5. **A clear record of activity.** Portfolio values, cash, holdings, dividends, fees and simulated tax events should be explainable and traceable.
6. **Incremental development.** Prefer small, testable changes over large architectural rewrites.

Stockypoo is an educational project, not a brokerage platform or a production accounting system.

## What Stockypoo is

Each user runs Stockypoo on their own Apple device and manages their own simulated portfolios.

The intended experience includes:

- Creating, editing, selecting, archiving and restoring portfolios.
- Choosing shares, exchange-traded funds (ETFs) and funds from an investment catalogue.
- Viewing investment information and historical price charts.
- Tracking holdings, portfolio cash and overall portfolio performance.
- Simulating investment transactions.
- Recording simulated dividends and exploring dividend income through monthly, annual and investment-level reporting.
- Converting market values into a portfolio's base currency.
- Recording simplified tax deductions directly against dividend and sale proceeds.
- Tracking the central Bandit Bank's fee income.

The initial focus is on UK and US investments, with the architecture intended to accommodate additional markets and providers over time.

## Core simulation principles

### Simulated money only

No real money enters or leaves Stockypoo. A simulated transaction does not contact a broker or execute on an exchange.

### Independent users

Each invited user has their own app installation, portfolios, provider credentials and locally stored data. There is no shared portfolio account or central portfolio server in the initial design.

### Real market information, simulated decisions

Market prices and other reference information can come from external data providers. The user's investment decisions and their financial consequences are simulated locally.

### The Bandit Bank

Stockypoo includes a central simulated institution called **Bandit Bank**.

Every simulated buy and sell transaction incurs a configurable transaction fee, initially **0.50%** for both purchases and sales. The fee is credited to Bandit Bank and recorded separately from the portfolio transaction. The rates can be changed in Tax & Bank Settings; changes apply to new trades only.

### Realistic, simplified rules

The simulator should behave plausibly, but it is not intended to reproduce every detail of real-world brokerage, tax or settlement systems. Rules should be understandable and, where appropriate, configurable.

---

## Portfolio and investment concepts

### Portfolios

A portfolio represents a user's simulated investment account. The current model includes:

- A portfolio name and optional notes.
- A creation date and portfolio start date.
- Starting capital.
- A cash balance.
- A cumulative Tax Paid total for reporting; tax is already deducted from cash.
- A base currency (initially GBP).
- Active and archived status.

Archiving a portfolio preserves its financial records rather than deleting them. A restored portfolio can be made active again.

### Investments

The investment catalogue represents instruments that can be held in portfolios. The initial asset categories are:

- Individual shares.
- Exchange-traded funds (ETFs).
- Funds.

An investment has identifying information such as its symbol, company or fund name, exchange, country, currency and provider instrument identifier.

Stockypoo uses canonical exchange and country values internally. A market-data adapter is responsible for translating those values into the identifiers expected by its own provider.

### Holdings and transactions

The data model separates an investment from a portfolio holding and from the transactions that affect it. This supports a history of simulated activity rather than relying only on a manually edited current balance.

The intended transaction record includes the investment, portfolio, transaction type, quantity, price, currency conversion where applicable, fee and transaction status.

### Performance

Portfolio performance is based on the combination of cash and the market value of holdings. Historical daily price records and portfolio performance snapshots provide the foundation for charts and performance history.

The performance screen can show either portfolio value or period return, for all portfolios combined or for an individual portfolio. Available periods include one month, three months, six months, one year, three years, five years and all available history. Combined returns are calculated from the combined starting and ending values, rather than averaging individual portfolio percentages.

### Dividend income reporting

The Dividend Income screen reports recorded dividend payments across all portfolios or for an individual portfolio. It includes gross income, withholding tax, estimated dividend tax and net income, with monthly charts, breakdowns by investment, annual summaries and payment history. Annual summaries can use UK tax years or calendar years.

This screen reports recorded payments. Announced or expected future dividend events are separate market data and should not be confused with income already received by a simulated portfolio.

### Dividends

Dividend events are kept separately from simulated dividend payments to portfolios. This distinction allows the app to represent a market-announced dividend and then calculate the simulated income due to a portfolio based on its eligible holding.

---

## Market data

Stockypoo is designed to use external market data for reference prices and investment information.

The initial market-data requirements are:

- UK and US market coverage.
- Individual shares and ETFs, with funds supported where the provider offers suitable data.
- Daily end-of-day prices.
- As much usable historical daily data as the provider makes available.
- Dividend event information.
- Historical foreign-exchange rates for currency conversion.

Coverage depends on the provider, instrument, exchange, subscription and licence. The app must not assume that every instrument is available on every plan.

### Daily price history

Market prices are normalized into a common Stockypoo representation before they are saved. A daily price record can contain:

- Trading date.
- Open, high, low and close prices.
- Adjusted close, when supplied.
- Trading volume.
- Quoted currency.
- Data-source identifier.
- Fetch timestamp.

Price history is stored locally so that charts and portfolio calculations do not need to request the same historical data repeatedly.

### Synchronisation

Market-data synchronisation is designed to:

- Identify missing date ranges.
- Fetch only the required history where possible.
- Revisit a recent period to correct late or revised data.
- Validate returned records before importing them.
- Update local records without creating duplicate daily bars.
- Record successful coverage and sync state.
- Report errors and support cancellation.
- Resume catalogue work fairly by prioritising instruments least recently attempted.
- Pause a catalogue queue when a provider reports a rate limit or exhausted daily request allowance.
- Persist progress as individual instruments are processed, so completed work is not needlessly repeated after interruption.
- Run supported corporate-action synchronisation through iOS background processing when the operating system grants time.

Provider limits, such as maximum records per request and API credit limits, must be respected by each adapter. Background execution is best-effort: iOS controls when tasks run, and force-quitting the app prevents the system from relaunching it for background work.

### Dividends and foreign exchange

Dividend events and exchange rates have their own normalized models and import paths. Portfolio valuation first checks locally stored exchange rates. If a required rate is missing, Stockypoo requests the historical rate on demand from Twelve Data, with London Strategic Edge as a USD-to-GBP fallback, then saves the result locally. Subsequent valuations reuse the stored rate and the existing seven-day lookback. This avoids downloading and maintaining a large FX archive when only a small number of currency/date combinations are needed.

A provider may support daily prices while not supporting every other capability in Stockypoo. Unsupported capabilities should be reported honestly rather than silently treated as available.

---

## Provider independence

Market-data providers are accessed through a common `MarketDataProvider` protocol.

The price and corporate-action protocol returns Stockypoo-defined types such as:

- `MarketDataInstrument`
- `MarketDataPricePoint`
- `MarketDataDividendEvent`

Foreign-exchange retrieval is handled by the focused provider adapters and normalized exchange-rate records. It is requested only when portfolio valuation needs a rate that is not already stored.

Provider-specific response formats are translated inside the provider adapter. The rest of the app should work with normalized Stockypoo data, not raw provider JSON or provider-specific exchange codes.

### Provider selection

The app has a `MarketDataProviderOption` to represent the provider selected by the user. Each provider can have its own:

- Account and API credential.
- Authentication method.
- Instrument identifier rules.
- Exchange-code mapping.
- Request limits and pagination.
- Supported data capabilities.
- Error handling.

For example, Twelve Data uses MIC exchange identifiers such as `XLON` and `XNAS`. Those identifiers belong in the Twelve Data adapter, not in Stockypoo's general `StockExchange` model.

### Current provider integration

**London Strategic Edge** is integrated for the UK share catalogue and daily historical UK prices. It uses the provider's `uk_stocks` market for UK instruments. UK prices are quoted in pence and stored as `GBX`; the buy/sell workflow converts pence to pounds using the existing 0.01 factor. It also provides an on-demand USD-to-GBP fallback when Twelve Data is unavailable.

**Twelve Data** remains available for the existing US-market workflow and as the purchase/sale workflow's historical FX fallback when a rate is not already stored. **Alpha Vantage** is integrated separately for corporate-action history, including dividend and stock-split events. Corporate-action catalogue synchronisation is provider-neutral at the service layer, with provider-specific request and rate-limit handling kept inside each adapter.

Dividend income reporting uses locally recorded `DividendRecord` payments. The availability and completeness of underlying dividend events still depend on the corporate-actions provider and its coverage. Provider support is capability-specific rather than assumed from the existence of an API key.

Before using any provider, users must check that their account plan covers the instruments they want and permits the intended use of data in Stockypoo.

---

## Security and privacy

### API credentials

Provider API keys must never be embedded in source code, committed to GitHub, stored in Core Data or written to application logs.

Stockypoo stores a user's provider credential in **Apple Keychain** on that user's device.

The current Keychain configuration uses:

- A dedicated Stockypoo service identifier.
- A separate account entry for each provider.
- `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.

The `ThisDeviceOnly` setting means the credential is tied to that device and is not migrated to another device through backup restoration. The app sends the credential to the provider over HTTPS using the provider's required authentication mechanism.

Users should protect their devices and provider accounts, and should revoke an API key with the provider if they believe it has been exposed.

### Local data

The initial architecture stores portfolio and cached market data locally using Core Data. There is no central Stockypoo service receiving all users' portfolio records.

A user's provider account and its terms remain their responsibility. A small invited distribution group does not automatically remove provider licensing or data-display restrictions.

### Data minimisation

Only information needed by the app should be stored. Credentials should be kept separate from ordinary app data, and sensitive values should not be included in diagnostic output.

---

## Application architecture

Stockypoo is built with SwiftUI and Core Data, with market-data access separated behind provider protocols.

The principal architectural boundaries are:

### User interface

SwiftUI views present portfolios, investments, provider settings, charts and financial summaries. Views should delegate financial calculations and persistence work to appropriate model or service types rather than becoming the home of business rules.

### Persistence

Core Data stores the user's local simulation data and cached market information. The project uses an `.xcdatamodeld` data model and generated `NSManagedObject` subclasses.

**The project uses Core Data, not SwiftData.**

### Domain and services

Dedicated services handle work such as market-data importing and synchronisation, dividend calculations, foreign-exchange lookups, tax processing, realised gain/loss calculations and portfolio performance.

### Market-data adapters

Provider adapters implement `MarketDataProvider` and isolate supplier-specific authentication, requests, response decoding and identifier mapping.

### Data validation

Imported market data is checked before it is persisted. Validation includes such things as valid dates, positive prices, consistent OHLC values, non-negative volume and matching currency information. Duplicate daily records are updated rather than blindly inserted.

This separation is intended to make the financial simulation easier to test and the market-data providers easier to replace.

---

## Technology stack

| Area | Technology |
|---|---|
| Language | Swift 5 |
| User interface | SwiftUI |
| Local persistence | Core Data |
| Charts | Swift Charts |
| Secure credentials | Apple Keychain / Security |
| Networking | URLSession |
| Target platform | iOS 16.2 or later |
| Development IDE | Xcode 14.2 |
| Distribution | Private TestFlight testing |

The project is developed for Apple's platforms and APIs available to the selected deployment target. It does not depend on SwiftData.

---

## Data model overview

The Core Data model contains entities for the main areas of the simulation.

| Area | Main entities |
|---|---|
| Portfolio setup | `Portfolio` |
| Investment catalogue | `Stock` |
| Portfolio positions | `Holding` |
| Simulated trading | `TradeTransaction` |
| Bandit Bank | `BanditBankEntry` |
| Simulated tax | `TaxTransaction` |
| Dividend records | `DividendRecord` |
| Market prices | `DailyPriceBar` |
| Market dividend information | `MarketDividendEvent` |
| Currency conversion | `ExchangeRate` |
| Synchronisation | `MarketDataSyncState` |
| Performance history | `PortfolioPerformanceSnapshot` |

The exact attributes and relationships are defined in the Core Data model inside the Xcode project. This table is a conceptual guide, not a replacement for the model definition.

---

## Currency and tax simulation

### Base currency

The initial portfolio base currency is GBP. Market instruments can be quoted in other currencies, including USD.

Market prices and dividend amounts remain associated with their source currency. Conversion into GBP uses exchange-rate data and an explicit rate direction and date.

Currency conversion should be visible and traceable. A converted amount should not be mistaken for the original market-currency amount.

### Tax

Stockypoo includes a simplified tax simulation for educational purposes. Dividend withholding and estimated dividend tax are deducted before net dividend cash is credited. For new foreign dividends, withholding is a treaty-rate estimate, credited against the estimated UK dividend tax. Capital gains tax is deducted from sale proceeds and recalculated when later transactions or tax rules change. The cumulative Tax Paid figure is a reporting total, not a further restriction on available cash.

The tax engine is not a tax-return calculator and must not be relied upon for actual tax decisions. Rules can differ by jurisdiction and change over time. The simulator deliberately favours understandable, configurable behaviour over exact compliance with real tax legislation.

---

## Development environment

The current development setup is:

- macOS Monterey 12.7.6.
- Xcode 14.2.
- Swift 5.
- iOS deployment target 16.2.
- Organization identifier: `uk.banditsoftware`.
- Bundle identifier: `uk.banditsoftware.Stockypoo`.

The repository is:

[BanditSoftware2026/Stockypoo](https://github.com/BanditSoftware2026/Stockypoo)

The `main` branch is the working branch.

### Prerequisites

To build the project, you need:

1. A Mac capable of running the specified Xcode version.
2. Xcode 14.2 with the iOS SDK and simulator runtimes required by the project.
3. Access to this private GitHub repository.
4. An Apple development signing identity if you want to install the app on a physical device.
5. A London Strategic Edge account and API key for UK prices (and optional USD-to-GBP fallback); a Twelve Data account and API key for the current US-market workflow and on-demand FX; and an Alpha Vantage key for dividend and split history.

Do not put API keys into source files or project configuration.

---

## Building the app

1. Clone the repository:

   ```bash
   git clone https://github.com/BanditSoftware2026/Stockypoo.git
   ```

2. Open `Stockypoo.xcodeproj` in Xcode.

3. Select the Stockypoo app scheme.

4. Select an iOS simulator or a connected device.

5. Check the signing settings if building for a physical device.

6. Build and run.

7. To test market-data connectivity, open Provider Settings and enter the API key for the provider capability you want to use. FX rates are fetched only when a portfolio valuation needs one and no suitable rate is already stored.

The project uses a manually maintained Xcode project file. When adding a new Swift source file, make sure it is included in the appropriate Xcode group and the app target's Compile Sources build phase.

---

## Testing and development approach

Development is intentionally incremental.

When changing the project:

- Make one logical change at a time.
- Keep provider-specific behaviour inside provider adapters.
- Keep financial rules out of SwiftUI view bodies where practical.
- Preserve existing Core Data data and avoid unnecessary model migrations.
- Validate external data before saving it.
- Keep credentials out of source control and logs.
- Build and test after each meaningful change.
- Prefer focused changes to broad rewrites.

Market-data integration should be tested with valid, invalid, expired and rate-limited credentials where practical. Import logic should be tested for duplicate records, invalid values, missing data and corrections to previously imported dates.

Financial calculations should be tested with small, explicit examples whose expected results can be checked by hand.

---

## Distribution

The intended initial distribution is a **private TestFlight group** for a small number of invited friends, referred to as **Stockypoo Pals**.

This is not intended to be a public investment app at this stage.

TestFlight is a testing and distribution mechanism, not a guarantee that a provider permits the app's use of its data. Each user must follow the applicable provider account, API and market-data licence terms.

---

## Current limitations

The project is under active development. In particular:

- The initial supported exchange list is limited to selected UK and US markets.
- Instrument availability depends on the provider's coverage and the user's subscription.
- Market-data coverage and corporate-action availability vary by provider, market, instrument and subscription.
- Dividend reporting summarises recorded simulated payments; it does not imply that every market dividend event is available or that future announced dividends are included.
- Background synchronisation is scheduled on a best-effort basis by iOS and is not guaranteed to run at a particular time.
- Provider capabilities are not interchangeable unless each provider implements the relevant protocol operations.
- Historical data depth, corrections, request limits and API usage depend on provider rules.
- Market data from different providers may differ in coverage, timestamps, adjustments and values.
- Tax and accounting behaviour is simplified for simulation and is not suitable for real-world financial reporting.
- The app does not execute real transactions or connect to a broker.

---

## Roadmap

The roadmap is indicative and will evolve as the project develops.

### Market data

- Continue improving corporate-action coverage and verification across providers.
- Extend provider capability support for additional market-data sources.
- Improve historical data handling for provider request limits and large date ranges.
- Expand supported exchanges and countries.
- Make provider coverage and data freshness clear to users.

### Investment simulation

- Complete and refine the simulated buy and sell workflows.
- Apply the configurable Bandit Bank buy and sell commission rates consistently to new simulated trades.
- Ensure cash, holdings, transactions and tax records remain reconciled.
- Improve transaction history and portfolio activity explanations.

### Portfolio experience

- Continue refining portfolio performance and historical reporting.
- Improve investment research and catalogue information.
- Explore reporting for announced and expected dividend income, clearly separated from payments already recorded.
- Improve accessibility and iPhone/iPad layouts.

### Quality and release

- Expand unit and integration tests for financial calculations and data imports.
- Test provider error handling and usage limits.
- Refine private TestFlight distribution and onboarding.

---

## Project structure

The Xcode project is organised into logical groups for application code, models, services and views. The Core Data model is maintained in the project and generates the managed-object classes.

Key model and service responsibilities include:

- **Portfolio and investment models:** represent simulated accounts, instruments, holdings and transactions.
- **Market reference data:** define provider-independent country and exchange values.
- **Market-data protocol and adapters:** define normalized provider operations and supplier-specific implementations.
- **Import and sync services:** validate, store and maintain local market history.
- **Dividend, FX, tax and performance services:** calculate the financial effects represented by the simulator.
- **SwiftUI views:** present and manage the user-facing workflows.

Refer to the Xcode project navigator for the authoritative current file layout.

---

## Disclaimer

Stockypoo is a pretend investment simulator created for education and experimentation.

It does not provide financial, investment, tax or legal advice. It does not execute trades, provide brokerage services, hold funds or guarantee the accuracy or availability of third-party market data.

Market data is supplied by external providers and may be delayed, incomplete, revised or subject to separate licence terms. Simulated tax and financial calculations are simplified and may not reflect the rules that apply to any real person.

**Never use Stockypoo's simulated results as the basis for a real investment or tax decision.**

---

## About

**Stockypoo** is a Bandit Software project.

Repository: [github.com/BanditSoftware2026/Stockypoo](https://github.com/BanditSoftware2026/Stockypoo)
