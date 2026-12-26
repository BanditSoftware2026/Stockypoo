# Dividend withholding data

This directory contains machine-readable UK treaty withholding-rate data used by Stockypoo.

## Scope

The initial dataset is for **ordinary portfolio dividends beneficially owned by a UK-resident individual**. Each `treatyRate` is the maximum source-country rate permitted by the relevant UK double taxation agreement. It is not a prediction of the broker's actual deduction and is not necessarily the final domestic-law rate.

The dataset deliberately does not populate a domestic statutory rate. HMRC treaty summaries explain that domestic rates may be higher or lower than treaty rates. A future extension must obtain domestic rates from an authoritative source for each country before calculating an expected deduction.

## Current coverage

- United States (US)
- Canada (CA)
- Australia (AU)
- France (FR)
- Germany (DE)
- Norway (NO), checked by hand: HMRC page DT14505 has no rates table, so the record sets `automatedCheck` to `false`

The rates and special-case notes are sourced from the linked HMRC Double Taxation Relief Manual treaty summaries. Source URLs are stored alongside each record so the app and maintainers can trace the basis for a rate.

## Important limitations

- A treaty rate is conditional on the investor being entitled to treaty benefits, including beneficial ownership and any applicable residence or anti-abuse conditions.
- Actual withholding depends on local law, broker processing, valid tax forms and the nature of the distribution.
- Australian dividends may be franked, partly franked or unfranked. The unfranked portion is treated differently from the franked portion.
- Property income distributions, REIT distributions, pension arrangements, corporate direct investments and other special categories must not be treated as ordinary portfolio dividends.
- Missing or unsupported data must remain unavailable. Do not silently substitute zero.
- Historical dividend calculations must retain the rate that was used at the time; refreshing this file must not rewrite historical transactions.

## Automated updates

The GitHub Actions workflow in `.github/workflows/update-hmrc-dividend-rates.yml` periodically checks the HMRC treaty-summary pages.

The scraper only updates the ordinary `Portfolio dividends` row. It fails closed if a page cannot be fetched, the row cannot be found, or the rate cannot be parsed. Changes are proposed through a pull request rather than silently published to the default branch.

A generated change must be reviewed against the treaty text and any HMRC country-specific notes before merging. The scraper is a change detector and data extractor, not a substitute for legal interpretation.

## Data fields

- `sourceCountry`: ISO 3166-1 alpha-2 country code of the dividend-paying company's tax residence.
- `treatyRate`: decimal fraction (15% is `0.15`).
- `effectiveFrom`: date (`yyyy-MM-dd`) from which the treaty terms apply to tax withheld at source. Set it when verifying a changed rate, using the treaty publication or the HMRC "Agreements in force" page. Also update `generatedAt`. The app checks for a new copy daily.
- `article`: dividend article in the treaty.
- `hmrcManualReference`: HMRC manual page identifier.
- `sourceURL`: HMRC treaty-summary page used by the automated check.
- `specialRates`: explicitly described non-portfolio rates; these are informational and must not be selected for an ordinary individual investor.
- `reviewStatus`: `verified` for the initially checked source record; an automatically changed rate is marked `reviewRequired`.

## Primary HMRC references

- [United States – DT19852](https://www.gov.uk/hmrc-internal-manuals/double-taxation-relief/dt19852)
- [Canada – DT4604](https://www.gov.uk/hmrc-internal-manuals/double-taxation-relief/dt4604)
- [Australia – DT2654](https://www.gov.uk/hmrc-internal-manuals/double-taxation-relief/dt2654)
- [France – DT7264](https://www.gov.uk/hmrc-internal-manuals/double-taxation-relief/dt7264)
- [Germany – DT7904](https://www.gov.uk/hmrc-internal-manuals/double-taxation-relief/dt7904)

Related HMRC guidance:

- [INTM164020 – Dividend articles in double taxation agreements](https://www.gov.uk/hmrc-internal-manuals/international-manual/intm164020)
- [INTM164040 – Portfolio shareholders](https://www.gov.uk/hmrc-internal-manuals/international-manual/intm164040)
- [Australia – DT2654A notes on franked and unfranked dividends](https://www.gov.uk/hmrc-internal-manuals/double-taxation-relief/dt2654a)
