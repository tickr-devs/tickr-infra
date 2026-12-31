"""ops/aws/bot/feed/tickr-feed-setup: what it refuses, writes and removes, run on a folder that
stands for the server's root, with the host's commands replaced by recorders."""

import subprocess
import tempfile
import unittest
from pathlib import Path

BOT = Path(__file__).resolve().parents[1] / "bot"
SCRIPT = BOT / "feed" / "tickr-feed-setup"
UNIT = "etc/systemd/system/tickr-feed-secrets.service"
DROP_IN = "etc/systemd/system/docker.service.d/tickr-feed.conf"
SITE = "etc/caddy/sites/feed.caddy"
GOOD = ("1503", "8780", "feed.example.com", "8.8.8.8", "1.1.1.1")
RULE = "OUTPUT -d 169.254.169.254 -m owner --uid-owner 1503 -j REJECT"

# Each command writes its call to $ROOT/calls. Accounts and iptables rules are files there.
COMMANDS = {
    "id": '[ -f "$ROOT/users/${2:-$1}" ] || exit 1; cat "$ROOT/users/${2:-$1}"',
    "getent": '[ -f "$ROOT/groups/$2" ]',
    "groupadd": 'touch "$ROOT/groups/$3"',
    "groupdel": 'rm "$ROOT/groups/$1"',
    "useradd": 'for last; do :; done; echo "$2" > "$ROOT/users/$last"',
    "userdel": 'rm "$ROOT/users/$1"',
    "iptables": 'act=$1; shift; f="$ROOT/rules"; touch "$f"\n'
                'case $act in -C) grep -qxF -- "$*" "$f";; -I) echo "$*" >> "$f";;\n'
                '-D) grep -qxF -- "$*" "$f" && { grep -vxF -- "$*" "$f" > "$f.new"; mv "$f.new" "$f"; };; esac',
    "docker": '[ ! -f "$ROOT/running" ] || echo container',
    "caddy": '[ ! -f "$ROOT/caddy-refuses" ]',
    "systemctl": ":",
}


class SetupTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = root = Path(folder.name)
        for name in ("bin", "users", "groups", "tmp", "run/tickr-feed", "srv/tickr/etc", "etc/caddy"):
            (root / name).mkdir(parents=True)
        for name, body in COMMANDS.items():
            path = root / "bin" / name
            path.write_text(f'#!/bin/bash\necho "{name} $*" >> "$ROOT/calls"\n{body}\n')
            path.chmod(0o755)
        for name, uid in (("tickr", 1500), ("tickr-auth", 1501), ("tickr-keys", 1502)):
            (root / "users" / name).write_text(f"{uid}\n")
        for name in (UNIT, DROP_IN):
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            (root / name).write_text("[Unit]\n")
        (root / "run/tickr-feed/env").write_text("")
        etc = root / "srv/tickr/etc"
        (etc / "domain.env").write_text("TICKR_DOMAIN=api.example.com\n")
        (etc / "ports.env").write_text("TICKR_API_PORT=8765\nTICKR_API_REMOTE_PORT=8767\n")
        (etc / "auth.env").write_text("TICKR_AUTH_UID=1501\nTICKR_AUTH_PORT=8770\nTICKR_AUTH_REVOKE_PORT=8771\n")
        self.moved("etc/caddy/Caddyfile", BOT / "files" / "Caddyfile")
        self.script = self.moved("script", SCRIPT)

    def moved(self, name: str, source: Path) -> Path:
        """A copy of `source` in the root whose absolute paths are the root's."""
        text = source.read_text()
        for top in ("/etc/caddy", "/etc/systemd", "/srv/tickr", "/run/tickr-feed"):
            text = text.replace(top, f"{self.root}{top}")
        path = self.root / name
        path.write_text(text)
        return path

    def run_it(self, *arguments: str) -> tuple[int, str]:
        env = {"PATH": f"{self.root}/bin:/usr/bin:/bin", "ROOT": str(self.root), "TMPDIR": f"{self.root}/tmp"}
        done = subprocess.run(["/bin/bash", str(self.script), *arguments],
                              env=env, capture_output=True, text=True)
        self.assertEqual(list((self.root / "tmp").iterdir()), [], "a temporary file is left behind")
        return done.returncode, done.stdout + done.stderr

    def there(self, name: str) -> bool:
        return (self.root / name).exists()

    def test_a_good_run_opens_the_name_to_the_given_addresses_only(self):
        self.assertEqual(self.run_it(*GOOD)[0], 0)
        self.assertEqual((self.root / SITE).read_text(), """feed.example.com {
	@bots remote_ip 8.8.8.8 1.1.1.1
	handle @bots {
		reverse_proxy 127.0.0.1:8780
	}
	handle {
		abort
	}
}
""")
        self.assertEqual((self.root / "srv/tickr/etc/feed.env").read_text(), "TICKR_FEED_UID=1503\n")
        self.assertEqual((self.root / "rules").read_text(), f"{RULE}\n")

    def test_a_second_run_adds_no_second_rule(self):
        self.run_it(*GOOD)
        self.assertEqual(self.run_it(*GOOD)[0], 0)
        self.assertEqual((self.root / "rules").read_text(), f"{RULE}\n")

    def test_wrong_input_is_refused_before_anything_is_written(self):
        uid, port, name, address, _ = GOOD
        for wrong in ((uid, port, name),
                      (uid, port, name, "8.8.8.0/24"), (uid, port, name, "10.0.0.5"),
                      (uid, port, name, "bot.example.com"), (uid, port, name, address, "0.0.0.0"),
                      (uid, port, "feed", address), (uid, port, "a.b {", address),
                      ("0", port, name, address), ("1500", port, name, address),
                      ("1501", port, name, address), ("1502", port, name, address),
                      (uid, "0", name, address), (uid, "65536", name, address),
                      (uid, "99999999999999999999", name, address),
                      (uid, "8765", name, address), (uid, "8767", name, address),
                      (uid, "8770", name, address), (uid, "8771", name, address)):
            with self.subTest(wrong):
                self.assertEqual(self.run_it(*wrong)[0], 2)
                self.assertFalse(self.there(SITE) or self.there("users/tickr-feed") or self.there("rules"))

    def test_an_unknown_port_of_another_service_is_refused(self):
        (self.root / "srv/tickr/etc/auth.env").write_text("TICKR_AUTH_PORT=8770\n")
        code, output = self.run_it(*GOOD)
        self.assertEqual(code, 1)
        self.assertIn("TICKR_AUTH_REVOKE_PORT", output)

    def test_a_caddyfile_that_does_not_read_the_site_is_refused(self):
        (self.root / "etc/caddy/Caddyfile").write_text("api.example.com {\n}\n")
        code, output = self.run_it(*GOOD)
        self.assertEqual(code, 1)
        self.assertIn("does not import", output)
        self.assertFalse(self.there(SITE))

    def test_a_site_caddy_refuses_is_not_kept(self):
        (self.root / "caddy-refuses").touch()
        self.assertEqual(self.run_it(*GOOD)[0], 1)
        self.assertFalse(self.there(SITE))

    def test_the_site_before_a_refused_one_comes_back(self):
        self.run_it(*GOOD)
        before = (self.root / SITE).read_text()
        (self.root / "caddy-refuses").touch()
        self.assertEqual(self.run_it(*GOOD, "9.9.9.9")[0], 1)
        self.assertEqual((self.root / SITE).read_text(), before)

    def test_remove_deletes_all_it_made_and_a_second_time_changes_nothing(self):
        self.run_it(*GOOD)
        for _ in range(2):
            code, output = self.run_it("--remove")
            self.assertEqual(code, 0, output)
            for name in (SITE, "etc/caddy/sites", UNIT, DROP_IN, "run/tickr-feed", "srv/tickr/feed",
                         "srv/tickr/etc/feed.env", "users/tickr-feed", "groups/tickr-feed"):
                self.assertFalse(self.there(name), name)
            self.assertEqual((self.root / "rules").read_text(), "")
        self.assertTrue(self.there("users/tickr") and self.there("srv/tickr/etc/auth.env"))

    def test_remove_refuses_while_the_feed_runs(self):
        self.run_it(*GOOD)
        (self.root / "running").touch()
        self.assertEqual(self.run_it("--remove")[0], 1)
        self.assertTrue(self.there(SITE) and self.there(UNIT))


if __name__ == "__main__":
    unittest.main()
