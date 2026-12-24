"""Tests of claude_review_models: which version of a model family reviews."""

from __future__ import annotations

import json
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

from claude_review_models import exchange, list_models, newest, pick

IDS = [
    "claude-sonnet-9-9",
    "claude-opus-5",
    "claude-opus-5-5",
    "claude-opus-4-20250514",
    "claude-opus-4-8",
    "claude-3-opus-20240229",
    "claude-fable-5-2",
    "claude-fable-5-1",
]


class NewestTest(unittest.TestCase):
    def test_highest_version_of_the_family(self) -> None:
        self.assertEqual(newest("opus", IDS), "claude-opus-5-5")
        self.assertEqual(newest("fable", IDS), "claude-fable-5-2")

    def test_a_new_release_wins(self) -> None:
        self.assertEqual(newest("opus", [*IDS, "claude-opus-5-6"]), "claude-opus-5-6")
        self.assertEqual(newest("opus", [*IDS, "claude-opus-6"]), "claude-opus-6")

    def test_versions_compare_as_numbers(self) -> None:
        ids = ["claude-opus-5-9", "claude-opus-5-10"]
        self.assertEqual(newest("opus", ids), "claude-opus-5-10")

    def test_a_release_date_is_not_a_version(self) -> None:
        ids = ["claude-opus-4-20250514", "claude-opus-4-1"]
        self.assertEqual(newest("opus", ids), "claude-opus-4-1")

    def test_same_version_prefers_the_undated_id_then_the_later_date(self) -> None:
        dated = ["claude-opus-7-1-20270101", "claude-opus-7-1-20270301"]
        self.assertEqual(newest("opus", dated), "claude-opus-7-1-20270301")
        self.assertEqual(newest("opus", [*dated, "claude-opus-7-1"]), "claude-opus-7-1")

    def test_variants_are_not_releases(self) -> None:
        ids = ["claude-opus-5-5", "claude-opus-9-fast", "claude-opus-9-0-preview"]
        self.assertEqual(newest("opus", ids), "claude-opus-5-5")

    def test_none_when_the_family_is_absent(self) -> None:
        self.assertIsNone(newest("opus", ["claude-sonnet-5-6"]))


class PickTest(unittest.TestCase):
    def test_newest_of_each_family(self) -> None:
        models, note = pick(["fable", "opus", "opus"], lambda: IDS)
        self.assertEqual(models, {"fable": "claude-fable-5-2", "opus": "claude-opus-5-5"})
        self.assertEqual(note, "")

    def test_an_unreadable_list_leaves_the_version_to_the_cli(self) -> None:
        def fail() -> list[str]:
            raise OSError("no route")

        models, note = pick(["fable", "opus"], fail)
        self.assertEqual(models, {"fable": "fable", "opus": "opus"})
        self.assertEqual(note, "the model list could not be read (OSError)")

    def test_a_missing_family_leaves_only_its_version_to_the_cli(self) -> None:
        models, note = pick(["fable", "opus"], lambda: ["claude-opus-5-5"])
        self.assertEqual(models, {"fable": "fable", "opus": "claude-opus-5-5"})
        self.assertEqual(note, "the model list has no fable model")


class Api(BaseHTTPRequestHandler):
    """A stand-in for the two Claude API endpoints."""

    def answer(self, status: int, body: object) -> None:
        self.send_response(status)
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())

    def do_POST(self) -> None:  # noqa: N802 - the name http.server calls
        body = json.loads(self.rfile.read(int(self.headers["content-length"])))
        self.server.exchanged = (self.path, body)
        self.answer(200, {"access_token": "short-lived", "expires_in": 600})

    def do_GET(self) -> None:  # noqa: N802 - the name http.server calls
        if self.headers["Authorization"] != "Bearer short-lived":
            self.answer(401, {"type": "error"})
            return
        data = [{"type": "model", "id": "claude-opus-5-5"}]
        self.answer(200, {"data": data, "has_more": self.server.has_more})

    def log_message(self, *args: object) -> None:
        """Keeps the request log out of the test output."""


class RequestTest(unittest.TestCase):
    def setUp(self) -> None:
        self.server = HTTPServer(("127.0.0.1", 0), Api)
        self.server.has_more = False
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def test_exchange_sends_the_oidc_token_and_the_rule(self) -> None:
        environ = {
            "ANTHROPIC_FEDERATION_RULE_ID": "rule",
            "ANTHROPIC_ORGANIZATION_ID": "organization",
            "ANTHROPIC_SERVICE_ACCOUNT_ID": "account",
            "ANTHROPIC_WORKSPACE_ID": "workspace",
        }
        self.assertEqual(exchange("oidc", environ, self.url), "short-lived")
        path, body = self.server.exchanged
        self.assertEqual(path, "/v1/oauth/token")
        self.assertEqual(body, {
            "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
            "assertion": "oidc",
            "federation_rule_id": "rule",
            "organization_id": "organization",
            "service_account_id": "account",
            "workspace_id": "workspace",
        })

    def test_list_models_returns_the_ids(self) -> None:
        self.assertEqual(list_models("short-lived", self.url), ["claude-opus-5-5"])

    def test_a_refused_token_is_reported_by_its_status(self) -> None:
        _, note = pick(["opus"], lambda: list_models("secret-value", self.url))
        self.assertEqual(note, "the model list could not be read (HTTPError 401)")

    def test_a_token_that_cannot_be_a_header_is_not_repeated(self) -> None:
        with self.assertRaisesRegex(ValueError, "secret-value"):
            list_models("secret-value\n", self.url)
        _, note = pick(["opus"], lambda: list_models("secret-value\n", self.url))
        self.assertEqual(note, "the model list could not be read (ValueError)")

    def test_a_partial_list_is_refused(self) -> None:
        self.server.has_more = True
        with self.assertRaisesRegex(ValueError, "longer than"):
            list_models("short-lived", self.url)


if __name__ == "__main__":
    unittest.main()
