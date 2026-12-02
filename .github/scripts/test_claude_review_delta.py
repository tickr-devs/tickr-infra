"""Tests of claude_review_delta: reading the review record from a job log, and when a review
covers only the changes since the last one."""

from __future__ import annotations

import unittest

from claude_review_delta import delta_base, record

HEAD = "b" * 40
PREVIOUS = "a" * 40
MERGE_BASE = "c" * 40
MODEL = "claude-opus-5-5"
STAMP = "2026-12-02T04:46:19.1234567Z"
LINE = (
    f"claude-review-record pr=27 head={PREVIOUS} base=main merge-base={MERGE_BASE} "
    f"model={MODEL}"
)
RECORD = {"commit": PREVIOUS, "base": "main", "merge_base": MERGE_BASE, "model": MODEL}
CURRENT = {"base": "main", "merge_base": MERGE_BASE}


class RecordTest(unittest.TestCase):
    def test_one_record_line_is_read(self) -> None:
        log = f"{STAMP} Run python3 review\n{STAMP} {LINE}\n{STAMP} done\n"
        self.assertEqual(record(log, "27"), RECORD)

    def test_a_line_without_timestamp_is_read(self) -> None:
        self.assertEqual(record(LINE, "27"), RECORD)

    def test_no_record_line_gives_nothing(self) -> None:
        self.assertEqual(record(f"{STAMP} Run python3 review\n", "27"), {})

    def test_two_record_lines_give_nothing(self) -> None:
        forged = LINE.replace(MODEL, "claude-fable-5-2")
        self.assertEqual(record(f"{STAMP} {LINE}\n{STAMP} {forged}\n", "27"), {})
        self.assertEqual(record(f"{STAMP} {LINE}\n{STAMP} {LINE}\n", "27"), {})

    def test_another_pull_request_gives_nothing(self) -> None:
        self.assertEqual(record(LINE, "28"), {})
        self.assertEqual(record(LINE, "2"), {})

    def test_the_unexpanded_command_does_not_count(self) -> None:
        command = (
            'echo "claude-review-record pr=$PR head=$HEAD_SHA base=$BASE_REF '
            'merge-base=$merge_base model=$model"'
        )
        self.assertEqual(record(f"{STAMP} {command}\n{STAMP} {LINE}\n", "27"), RECORD)

    def test_a_line_with_more_text_does_not_count(self) -> None:
        self.assertEqual(record(f"{STAMP} {LINE} trailing\n", "27"), {})
        self.assertEqual(record(f"{STAMP} x {LINE}\n", "27"), {})
        self.assertEqual(record(f"x {LINE}\n", "27"), {})


class DeltaBaseTest(unittest.TestCase):
    def test_same_model_and_base_with_a_delta_reviews_the_changes_since(self) -> None:
        self.assertEqual(delta_base(RECORD, CURRENT, HEAD, MODEL, True), PREVIOUS)

    def test_no_delta_patch_is_a_full_review(self) -> None:
        self.assertIsNone(delta_base(RECORD, CURRENT, HEAD, MODEL, False))

    def test_no_earlier_review_is_a_full_review(self) -> None:
        for previous in ({}, None, [PREVIOUS]):
            self.assertIsNone(delta_base(previous, CURRENT, HEAD, MODEL, True))

    def test_the_same_head_again_is_a_full_review(self) -> None:
        previous = {**RECORD, "commit": HEAD}
        self.assertIsNone(delta_base(previous, CURRENT, HEAD, MODEL, True))

    def test_another_model_is_a_full_review(self) -> None:
        for model in ("claude-fable-5-2", None, ""):
            previous = {**RECORD, "model": model}
            self.assertIsNone(delta_base(previous, CURRENT, HEAD, MODEL, True))

    def test_a_changed_base_branch_or_merge_base_is_a_full_review(self) -> None:
        for current in (
            {"base": "release", "merge_base": MERGE_BASE},
            {"base": "main", "merge_base": "d" * 40},
            {"base": "main"},
            {"base": "", "merge_base": MERGE_BASE},
            None,
        ):
            self.assertIsNone(delta_base(RECORD, current, HEAD, MODEL, True))

    def test_a_commit_that_is_not_a_full_id_is_a_full_review(self) -> None:
        for commit in (None, "", "a" * 7, "A" * 40, "g" * 40, "a" * 41, 12):
            previous = {**RECORD, "commit": commit}
            self.assertIsNone(delta_base(previous, CURRENT, HEAD, MODEL, True))


if __name__ == "__main__":
    unittest.main()
