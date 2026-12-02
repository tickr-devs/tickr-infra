"""Tests of claude_review_threads: replies go only to the reviewer's own open threads."""

from __future__ import annotations

import json
import unittest

from claude_review_threads import THREAD_RULE, open_thread_ids, reply_refusal

THREADS = [
    {"id": 11, "path": "a.py", "line": 3, "body": "x"},
    {"id": 12, "path": "b.py", "line": None, "body": "y"},
]


class OpenThreadIdsTest(unittest.TestCase):
    def test_ids_of_the_open_threads(self) -> None:
        self.assertEqual(open_thread_ids(json.dumps(THREADS)), frozenset({11, 12}))

    def test_none_open(self) -> None:
        self.assertEqual(open_thread_ids("[]"), frozenset())

    def test_malformed_input_gives_no_ids(self) -> None:
        for bad in ("", "{", "{}", "[1]", '[{"id": "11"}]', '[{"id": true}]', '[{"path": "a"}]'):
            with self.subTest(bad=bad):
                self.assertEqual(open_thread_ids(bad), frozenset())


class ReplyRefusalTest(unittest.TestCase):
    def test_an_open_thread_is_accepted(self) -> None:
        self.assertIsNone(reply_refusal(11, frozenset({11})))

    def test_another_id_is_refused(self) -> None:
        self.assertIn("not an open thread", reply_refusal(99, frozenset({11})) or "")

    def test_a_non_integer_is_refused(self) -> None:
        for bad in ("11", 11.0, True, None):
            with self.subTest(bad=bad):
                self.assertIsNotNone(reply_refusal(bad, frozenset({11})))


class RuleTest(unittest.TestCase):
    def test_the_rule_names_both_tools_and_the_file(self) -> None:
        for word in ("open-threads.json", "comment_on_line", "add_to_thread"):
            self.assertIn(word, THREAD_RULE)


if __name__ == "__main__":
    unittest.main()
