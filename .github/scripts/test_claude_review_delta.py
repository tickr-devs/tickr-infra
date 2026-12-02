"""Tests of claude_review_delta: when a review covers only the changes since the last one."""

from __future__ import annotations

import unittest

from claude_review_delta import delta_base

HEAD = "b" * 40
PREVIOUS = "a" * 40
MODEL = "claude-opus-5-5"


class DeltaBaseTest(unittest.TestCase):
    def test_same_model_with_a_delta_reviews_the_changes_since(self) -> None:
        previous = {"commit": PREVIOUS, "model": MODEL}
        self.assertEqual(delta_base(previous, HEAD, MODEL, True), PREVIOUS)

    def test_no_delta_patch_is_a_full_review(self) -> None:
        previous = {"commit": PREVIOUS, "model": MODEL}
        self.assertIsNone(delta_base(previous, HEAD, MODEL, False))

    def test_no_earlier_review_is_a_full_review(self) -> None:
        self.assertIsNone(delta_base({}, HEAD, MODEL, True))
        self.assertIsNone(delta_base(None, HEAD, MODEL, True))
        self.assertIsNone(delta_base([PREVIOUS], HEAD, MODEL, True))

    def test_same_head_again_is_a_full_review(self) -> None:
        previous = {"commit": HEAD, "model": MODEL}
        self.assertIsNone(delta_base(previous, HEAD, MODEL, True))

    def test_another_model_is_a_full_review(self) -> None:
        for model in ("claude-fable-5-2", None, ""):
            previous = {"commit": PREVIOUS, "model": model}
            self.assertIsNone(delta_base(previous, HEAD, MODEL, True))

    def test_a_commit_that_is_not_a_full_id_is_a_full_review(self) -> None:
        for commit in (None, "", "a" * 7, "A" * 40, "g" * 40, "a" * 41, 12):
            previous = {"commit": commit, "model": MODEL}
            self.assertIsNone(delta_base(previous, HEAD, MODEL, True))


if __name__ == "__main__":
    unittest.main()
