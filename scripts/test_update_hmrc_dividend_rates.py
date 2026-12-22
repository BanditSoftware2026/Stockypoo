import unittest

from update_hmrc_dividend_rates import extract_portfolio_rate


class HMRCDividendRateParserTests(unittest.TestCase):
    def test_extracts_portfolio_rate_and_ignores_direct_investment_rate(self):
        html = """
        <table>
          <tr><th>Subject</th><th>Comments</th><th>Article</th></tr>
          <tr><td>Portfolio dividends</td><td>15% (Note 1)</td><td>10</td></tr>
          <tr><td>Dividends on direct investments</td><td>5%</td><td>10</td></tr>
        </table>
        """
        self.assertEqual(extract_portfolio_rate(html, "fixture"), 0.15)

    def test_fails_when_portfolio_row_is_missing(self):
        html = """
        <table>
          <tr><td>Dividends on direct investments</td><td>5%</td></tr>
        </table>
        """
        with self.assertRaisesRegex(RuntimeError, "Portfolio dividends row"):
            extract_portfolio_rate(html, "fixture")

    def test_fails_when_portfolio_rate_is_not_a_percentage(self):
        html = """
        <table>
          <tr><td>Portfolio dividends</td><td>See treaty text</td></tr>
        </table>
        """
        with self.assertRaisesRegex(RuntimeError, "no percentage"):
            extract_portfolio_rate(html, "fixture")

    def test_fails_when_rate_is_out_of_range(self):
        html = """
        <table>
          <tr><td>Portfolio dividends</td><td>150%</td></tr>
        </table>
        """
        with self.assertRaisesRegex(RuntimeError, "Out-of-range"):
            extract_portfolio_rate(html, "fixture")


if __name__ == "__main__":
    unittest.main()
