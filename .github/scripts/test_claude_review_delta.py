"""Tests of claude_review_delta: when a re-review looks only at what changed."""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from claude_review_delta import DELTA_FILE, PREVIOUS_FILE, delta_note

PREVIOUS = "0123456789abcdef0123456789abcdef01234567"
PATCH = "diff --git a/x b/x\n+y\n"


class DeltaNoteTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def write(self, previous: str | None, patch: str | None) -> str:
        if previous is not None:
            (self.dir / PREVIOUS_FILE).write_text(previous)
        if patch is not None:
            (self.dir / DELTA_FILE).write_text(patch)
        return delta_note(self.dir)

    def test_a_reviewed_ancestor_gives_the_note(self) -> None:
        note = self.write(PREVIOUS + "\n", PATCH)
        self.assertIn(PREVIOUS, note)
        self.assertIn(DELTA_FILE, note)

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
