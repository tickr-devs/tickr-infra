"""ops/aws/bot/files/tickr-secrets: which names of a shared secret reach which service's file."""

import json
import os
import pwd
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "bot" / "files" / "tickr-secrets"
ENV = {"tickr-bot/env": {"WEBULL_KEY": "w"},
       "tickr-bot/massive": {"MASSIVE_API_KEY": "first-bots-token",
                             "TICKR_FEED_MASSIVE_KEY": "massives-key",
                             "TICKR_FEED_TOKEN_FIRST": "first-bots-token"}}


class SplitTest(unittest.TestCase):
    def written(self, service: str, stored: dict) -> tuple[int, str, str]:
        """(exit code, the file, all output) of the script for `service`, with a fake `aws` that
        serves `stored` (a string in it is the error that secret's read fails with) and the
        script's folder and account put in a temporary place."""
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "stored.json").write_text(json.dumps(stored))
            aws = root / "aws"
            aws.write_text(f"#!{sys.executable}\n"
                           "import json, sys\n"
                           f"stored = json.load(open({str(root / 'stored.json')!r}))\n"
                           "name = sys.argv[sys.argv.index('--secret-id') + 1]\n"
                           "if name not in stored: sys.exit('ResourceNotFoundException')\n"
                           "if isinstance(stored[name], str): sys.exit(stored[name])\n"
                           "print(json.dumps(stored[name]))\n")
            aws.chmod(0o755)
            me = pwd.getpwuid(os.getuid()).pw_name
            text = SCRIPT.read_text().replace('"/run/', f'"{root}/run/')
            for account in ("tickr-auth", "tickr-keys", "tickr-feed", "tickr"):
                text = text.replace(f'env", "{account}")', f'env", "{me}")')
            # only root may give a folder away; the test runs as anybody
            text = text.replace("os.chown(", "(lambda *_: None)(")
            script = root / "script"
            script.write_text(text)
            done = subprocess.run([sys.executable, str(script), *([] if service == "bot" else [service])],
                                  env={"PATH": f"{root}:/usr/bin:/bin"}, capture_output=True, text=True)
            name = "tickr" if service == "bot" else f"tickr-{service}"
            target = root / "run" / name / "env"
            return (done.returncode, target.read_text() if target.exists() else "",
                    done.stdout + done.stderr)

    def test_the_bots_file_never_holds_the_feeds_names(self):
        code, text, output = self.written("bot", ENV)
        self.assertEqual((code, text), (0, "MASSIVE_API_KEY='first-bots-token'\nWEBULL_KEY='w'\n"))
        self.assertNotIn("token", output)

    def test_the_feeds_file_holds_only_its_names(self):
        code, text, _ = self.written("feed", ENV)
        self.assertEqual((code, text), (0, "TICKR_FEED_MASSIVE_KEY='massives-key'\n"
                                           "TICKR_FEED_TOKEN_FIRST='first-bots-token'\n"))

    def test_a_secret_without_the_feeds_names_gives_it_no_file(self):
        code, text, output = self.written("feed", {"tickr-bot/massive": {"MASSIVE_API_KEY": "k"}})
        self.assertEqual((code, text), (1, ""))
        self.assertIn("holds no variable of this service", output)

    def test_the_bot_without_a_market_key_is_as_before(self):
        self.assertEqual(self.written("bot", {"tickr-bot/env": {"A": "1"}})[:2], (0, "A='1'\n"))

    def test_a_bot_with_nothing_of_its_own_secret_starts_from_the_others(self):
        others = {name: value for name, value in ENV.items() if name != "tickr-bot/env"}
        code, text, output = self.written("bot", others)
        self.assertEqual((code, text), (0, "MASSIVE_API_KEY='first-bots-token'\n"))
        self.assertIn("tickr-bot/env has no value yet", output)

    def test_a_bot_with_no_secret_filled_gets_no_file(self):
        code, text, output = self.written("bot", {})
        self.assertEqual((code, text), (1, ""))
        self.assertIn("holds no variable of this service", output)

    def test_the_bots_own_secret_that_cannot_be_read_stops_the_start(self):
        for broken, cause in (("AccessDeniedException", "tickr-bot/env not read"),
                              (["WEBULL_KEY"], "tickr-bot/env is not a non-empty JSON object"),
                              ({}, "tickr-bot/env is not a non-empty JSON object")):
            with self.subTest(cause=cause):
                code, text, output = self.written("bot", {**ENV, "tickr-bot/env": broken})
                self.assertEqual((code, text), (1, ""))
                self.assertIn(cause, output)

    def test_another_service_still_needs_its_own_secret(self):
        self.assertEqual(self.written("auth", ENV)[:2], (1, ""))

    def test_tickr_auths_mail_key_joins_its_file_once_it_has_a_value(self):
        stored = {"tickr-auth/env": {"TICKR_AUTH_GRANT_KEY": "g"}, **ENV}
        self.assertEqual(self.written("auth", stored)[:2], (0, "TICKR_AUTH_GRANT_KEY='g'\n"))
        stored["tickr-auth/mail"] = {"TICKR_AUTH_SES_SECRET": "mail-secret"}
        code, text, output = self.written("auth", stored)
        self.assertEqual((code, text), (0, "TICKR_AUTH_GRANT_KEY='g'\n"
                                           "TICKR_AUTH_SES_SECRET='mail-secret'\n"))
        self.assertNotIn("mail-secret", output)
        self.assertNotIn("SES", self.written("bot", stored)[1])


if __name__ == "__main__":
    unittest.main()
