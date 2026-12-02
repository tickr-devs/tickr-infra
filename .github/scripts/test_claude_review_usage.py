"""Tests of claude_review_usage: summing the tokens of a review's runs."""

from __future__ import annotations

import unittest

from claude_review_usage import total_tokens, triage_usages

RUN = {
    "input_tokens": 10,
    "cache_creation_input_tokens": 200,
    "cache_read_input_tokens": 3000,
    "output_tokens": 40,
    "service_tier": "standard",
}


class TotalTokensTest(unittest.TestCase):
    def test_one_run(self) -> None:
        self.assertEqual(
            total_tokens([RUN]),
            {
                "input_tokens": 10,
                "cache_creation_input_tokens": 200,
                "cache_read_input_tokens": 3000,
                "output_tokens": 40,
            },
        )

    def test_triage_and_review_are_summed(self) -> None:
        total = total_tokens([RUN, RUN])
        self.assertIsNotNone(total)
        self.assertEqual(total["cache_read_input_tokens"], 6000)

    def test_no_run_is_unknown(self) -> None:
        self.assertIsNone(total_tokens([]))

    def test_a_run_without_usage_makes_it_unknown(self) -> None:
        self.assertIsNone(total_tokens([RUN, None]))

    def test_a_missing_or_bad_count_makes_it_unknown(self) -> None:
        for bad in (None, "10", -1, 1.5, True):
            run = {**RUN, "output_tokens": bad}
            self.assertIsNone(total_tokens([run]))
        missing = {key: value for key, value in RUN.items() if key != "input_tokens"}
        self.assertIsNone(total_tokens([missing]))


class TriageUsagesTest(unittest.TestCase):
    def test_no_triage_adds_nothing(self) -> None:
        self.assertEqual(triage_usages(False, []), [])

    def test_a_triage_with_a_result_adds_its_usage(self) -> None:
        self.assertEqual(triage_usages(True, [RUN]), [RUN])

    def test_a_triage_without_a_result_makes_the_total_unknown(self) -> None:
        self.assertIsNone(total_tokens([*triage_usages(True, []), RUN]))


if __name__ == "__main__":
    unittest.main()
