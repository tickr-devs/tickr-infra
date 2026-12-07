"""Tests of claude_review_delta: when a re-review looks only at what changed."""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from claude_review_delta import (
    DELTA_FILE,
    NO_MODEL,
    PREVIOUS_FILE,
    SAME_FILE,
    delta_note,
    same_change,
    unchanged_outcome,
)
from claude_review_usage import total_tokens

PREVIOUS = "0123456789abcdef0123456789abcdef01234567"
PATCH = "diff --git a/x b/x\n+y\n"


class DeltaNoteTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def write(self, previous: str | bytes | None, patch: str | bytes | None) -> str:
        for name, content in ((PREVIOUS_FILE, previous), (DELTA_FILE, patch)):
            if content is not None:
                data = content if isinstance(content, bytes) else content.encode()
                (self.dir / name).write_bytes(data)
        return delta_note(self.dir)

    def test_a_reviewed_ancestor_gives_the_note(self) -> None:
        note = self.write(PREVIOUS + "\n", PATCH)
        self.assertIn(PREVIOUS, note)
        self.assertIn(DELTA_FILE, note)

    def test_a_non_utf8_delta_still_gives_the_note(self) -> None:
        self.assertIn(PREVIOUS, self.write(PREVIOUS, b"+caf\xe9\n"))

    def test_a_non_utf8_commit_id_is_a_full_review(self) -> None:
        self.assertEqual(self.write(b"\xff" * 40, PATCH), "")

    def test_no_earlier_review_is_a_full_review(self) -> None:
        self.assertEqual(self.write(None, None), "")

    def test_a_missing_delta_is_a_full_review(self) -> None:
        self.assertEqual(self.write(PREVIOUS, None), "")

    def test_an_empty_delta_is_a_full_review(self) -> None:
        self.assertEqual(self.write(PREVIOUS, "\n"), "")

    def test_a_bad_commit_id_is_a_full_review(self) -> None:
        for bad in ("", "abc", PREVIOUS.upper(), PREVIOUS + "0", f"{PREVIOUS}\nmore"):
            with self.subTest(bad=bad):
                self.assertEqual(self.write(bad, PATCH), "")


if __name__ == "__main__":
    unittest.main()


class SameChangeTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def write(self, content: str | bytes) -> str | None:
        data = content if isinstance(content, bytes) else content.encode()
        (self.dir / SAME_FILE).write_bytes(data)
        return same_change(self.dir)

    def test_no_file_is_a_review(self) -> None:
        self.assertIsNone(same_change(self.dir))

    def test_an_approved_head_is_returned(self) -> None:
        self.assertEqual(self.write(PREVIOUS + "\n"), PREVIOUS)

    def test_anything_else_is_a_review(self) -> None:
        for content in ("", "abc", PREVIOUS + "0", PREVIOUS.upper(), b"\xff" * 40,
                        PREVIOUS + " " + PREVIOUS):
            with self.subTest(content=content):
                self.assertIsNone(self.write(content))

    def test_the_outcome_approves_without_a_model(self) -> None:
        outcome = unchanged_outcome(PREVIOUS)
        self.assertEqual(outcome["verdict"], "approve")
        self.assertEqual(outcome["model"], NO_MODEL)
        self.assertEqual((outcome["comments"], outcome["replies"], outcome["resolved"]),
                         ([], [], []))
        self.assertEqual(outcome["cost_usd"], 0.0)
        self.assertEqual(total_tokens([outcome["tokens"]]), outcome["tokens"])
        self.assertIn(PREVIOUS, outcome["summary"])


class ReReviewScopeTest(unittest.TestCase):
    def test_the_note_limits_new_problems_outside_the_change(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / PREVIOUS_FILE).write_text(PREVIOUS)
            (Path(tmp) / DELTA_FILE).write_text(PATCH)
            self.assertIn("bug, a security issue or a broken hard rule", delta_note(Path(tmp)))
