"""Tests of claude_review_comments: whose comments reach the reviewer."""

from __future__ import annotations

import unittest
from unittest import mock

from claude_review_comments import WORKFLOW_BOT, read_permission, trusted_comments

LEVELS = {"maintainer": "admin", "pusher": "write", "stranger": "read", "other[bot]": "none"}


def comment(author: str | None, at: str = "2026-01-01T00:00:00Z") -> dict[str, object]:
    return {"author": author, "at": at, "body": "text"}


class TrustedCommentsTest(unittest.TestCase):
    def authors(self, *names: str | None) -> list[object]:
        kept = trusted_comments([comment(name) for name in names], LEVELS.__getitem__)
        return [entry["author"] for entry in kept]

    def test_people_who_can_push_and_the_workflow_bot_are_kept(self) -> None:
        self.assertEqual(
            self.authors("maintainer", "pusher", WORKFLOW_BOT), ["maintainer", "pusher", WORKFLOW_BOT]
        )

    def test_strangers_other_bots_and_deleted_accounts_are_dropped(self) -> None:
        self.assertEqual(self.authors("stranger", "other[bot]", None), [])

    def test_the_association_is_not_used(self) -> None:
        comments = [
            {**comment("maintainer"), "author_association": "CONTRIBUTOR"},
            {**comment("stranger"), "author_association": "MEMBER"},
        ]
        kept = trusted_comments(comments, LEVELS.__getitem__)
        self.assertEqual([entry["author"] for entry in kept], ["maintainer"])

    def test_each_author_is_asked_once_and_the_order_is_by_time(self) -> None:
        asked: list[str] = []

        def permission(login: str) -> str:
            asked.append(login)
            return LEVELS[login]

        kept = trusted_comments(
            [comment("maintainer", "2026-01-03"), comment(WORKFLOW_BOT, "2026-01-01"),
             comment("maintainer", "2026-01-02")],
            permission,
        )
        self.assertEqual([c["at"] for c in kept], ["2026-01-01", "2026-01-02", "2026-01-03"])
        self.assertEqual(asked, ["maintainer"])


class ReadPermissionTest(unittest.TestCase):
    def ask(self, returncode: int, stdout: str = "", stderr: str = "") -> str:
        answer = mock.Mock(returncode=returncode, stdout=stdout, stderr=stderr)
        with (
            mock.patch("claude_review_comments.subprocess.run", return_value=answer),
            mock.patch.dict("os.environ", {"GH_REPO": "o/r"}),
        ):
            return read_permission("someone")

    def test_the_level_is_returned(self) -> None:
        self.assertEqual(self.ask(0, "write\n"), "write")

    def test_an_unknown_account_has_none(self) -> None:
        self.assertEqual(self.ask(1, stderr="gh: x is not a user (HTTP 404)"), "none")

    def test_another_failure_ends_the_run(self) -> None:
        with self.assertRaisesRegex(SystemExit, "someone"):
            self.ask(1, stderr="gh: Bad gateway (HTTP 502)")


if __name__ == "__main__":
    unittest.main()
