#!/usr/bin/env python3
"""Extract ordinary portfolio dividend treaty rates from HMRC summary pages.

This is deliberately a narrow scraper. It only reads the "Portfolio dividends"
row from the HMRC treaty-summary table. It does not infer domestic tax rates,
special distribution treatment, or investor eligibility.
"""

from __future__ import annotations

import json
import re
import sys
from datetime import date
from html.parser import HTMLParser
from pathlib import Path
from urllib.error import URLError
from urllib.request import Request, urlopen


ROOT = Path(__file__).resolve().parents[1]
DATA_PATH = ROOT / "TaxData" / "dividend-withholding-rates.json"
USER_AGENT = "Stockypoo-HMRC-Treaty-Rate-Monitor/1.0 (source-monitoring)"


class TableParser(HTMLParser):
    """Collect table rows and their cell text without relying on page layout."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.rows: list[list[str]] = []
        self.current_row: list[str] | None = None
        self.current_cell: list[str] | None = None

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        tag = tag.lower()
        if tag == "tr":
            self.current_row = []
        elif tag in ("td", "th") and self.current_row is not None:
            self.current_cell = []
        elif tag in ("br", "p", "li") and self.current_cell is not None:
            self.current_cell.append(" ")

    def handle_data(self, data: str) -> None:
        if self.current_cell is not None:
            self.current_cell.append(data)

    def handle_endtag(self, tag: str) -> None:
        tag = tag.lower()
        if tag in ("td", "th") and self.current_row is not None and self.current_cell is not None:
            self.current_row.append(" ".join("".join(self.current_cell).split()))
            self.current_cell = None
        elif tag == "tr" and self.current_row is not None:
            if self.current_row:
                self.rows.append(self.current_row)
            self.current_row = None
            self.current_cell = None


def fetch_html(url: str) -> str:
    request = Request(url, headers={"User-Agent": USER_AGENT})
    with urlopen(request, timeout=30) as response:
        if response.status != 200:
            raise RuntimeError(f"HMRC returned HTTP {response.status} for {url}")
        charset = response.headers.get_content_charset() or "utf-8"
        return response.read().decode(charset, errors="replace")


def extract_portfolio_rate(html: str, source_url: str) -> float:
    parser = TableParser()
    parser.feed(html)

    for row in parser.rows:
        if len(row) < 2:
            continue

        heading = re.sub(r"\s+", " ", row[0]).strip().casefold()
        if heading != "portfolio dividends":
            continue

        match = re.search(r"(?<!\d)(\d+(?:\.\d+)?)\s*%", row[1])
        if match is None:
            raise RuntimeError(f"Found Portfolio dividends row but no percentage in {source_url}")

        percentage = float(match.group(1))
        if not 0 <= percentage <= 100:
            raise RuntimeError(f"Out-of-range portfolio rate {percentage}% in {source_url}")

        return percentage / 100.0

    raise RuntimeError(f"Could not find the Portfolio dividends row in {source_url}")


def main() -> int:
    with DATA_PATH.open("r", encoding="utf-8") as file:
        dataset = json.load(file)

    records = dataset.get("records")
    if not isinstance(records, list) or not records:
        raise RuntimeError("Dataset has no records")

    extracted: list[tuple[dict, float]] = []

    # Fetch and validate every source before changing any record. A partial
    # scrape must never produce a partially updated dataset.
    for record in records:
        # Some HMRC pages are prose with no rates table; review those by hand.
        if record.get("automatedCheck") is False:
            print(f"{record.get('sourceCountry')}: skipped, manual review only")
            continue

        source_url = record.get("sourceURL")
        country = record.get("sourceCountry")
        if not source_url or not country:
            raise RuntimeError("Every record must have sourceCountry and sourceURL")

        try:
            html = fetch_html(source_url)
        except (URLError, TimeoutError) as error:
            raise RuntimeError(f"Unable to fetch HMRC source for {country}: {error}") from error

        rate = extract_portfolio_rate(html, source_url)
        extracted.append((record, rate))
        print(f"{country}: HMRC portfolio treaty rate {rate:.2%}")

    changed_countries: list[str] = []
    today = date.today().isoformat()

    for record, extracted_rate in extracted:
        current_rate = record.get("treatyRate")
        if current_rate is None or abs(float(current_rate) - extracted_rate) > 1e-9:
            record["treatyRate"] = extracted_rate
            record["reviewStatus"] = "reviewRequired"
            record["extractedChangeDate"] = today
            # The old date belongs to the old rate; the reviewer must supply a new one.
            record.pop("effectiveFrom", None)
            changed_countries.append(record["sourceCountry"])

    if changed_countries:
        dataset["generatedAt"] = today
        with DATA_PATH.open("w", encoding="utf-8") as file:
            json.dump(dataset, file, indent=2, ensure_ascii=False)
            file.write("\n")
        print("Changed treaty rates require review: " + ", ".join(changed_countries))
    else:
        print("No treaty-rate changes detected; dataset left unchanged.")

    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"HMRC rate update failed: {error}", file=sys.stderr)
        raise SystemExit(1)
