"""Local checks of the deadline Lambda with stubbed AWS clients (no boto3, no network).

    python3 -m unittest discover -s ops/aws/labels-deadline/lambda
"""

import unittest
from unittest import mock

import deadline

SETTINGS = {
    "tag_key": "tickr-approval",
    "secret_id": "stub",
    "poll_seconds": 1,
    "margin_seconds": 1,
    "http_timeout_seconds": 1,
}
EVENT = {"approval_id": "appr-1", "tag_key": "tickr-approval"}


class ClientError(Exception):
    def __init__(self, code):
        super().__init__(code)
        self.response = {"Error": {"Code": code}}


class StubEc2:
    """Instances by id -> (approval tag value, state); terminate moves them on the next describe."""

    def __init__(self, instances, terminate_error=None, sticks=False):
        self.instances = dict(instances)
        self.terminate_error = terminate_error
        self.sticks = sticks
        self.terminate_calls = []

    def get_paginator(self, name):
        assert name == "describe_instances"
        return self

    def paginate(self, Filters):
        (flt,) = Filters
        assert flt["Name"] == "tag:tickr-approval"
        found = [
            {"InstanceId": i, "State": {"Name": state}}
            for i, (tag, state) in self.instances.items()
            if tag in flt["Values"]
        ]
        return [{"Reservations": [{"Instances": found}]}]

    def terminate_instances(self, InstanceIds, DryRun=False):
        self.terminate_calls.append((list(InstanceIds), DryRun))
        if self.terminate_error:
            raise ClientError(self.terminate_error)
        if DryRun:
            raise ClientError("DryRunOperation")
        if not self.sticks:
            for i in InstanceIds:
                self.instances[i] = (self.instances[i][0], "terminated")


class StubSecrets:
    def get_secret_value(self, SecretId):
        raise ClientError("AccessDeniedException")


class DeadlineTest(unittest.TestCase):
    def setUp(self):
        self.sent = []
        patcher = mock.patch.object(
            deadline, "send_telegram", lambda text, secrets, settings: self.sent.append(text) or True
        )
        patcher.start()
        self.addCleanup(patcher.stop)

    def run_with(self, ec2, event=EVENT, remaining=lambda: 600_000):
        return deadline.run(event, remaining, ec2, StubSecrets(), SETTINGS, sleep=lambda s: None)

    def test_terminates_only_the_approval_and_verifies(self):
        ec2 = StubEc2({"i-1": ("appr-1", "running"), "i-2": ("other", "running")})
        result = self.run_with(ec2)
        self.assertEqual(result["terminated"], ["i-1"])
        self.assertEqual(ec2.terminate_calls, [(["i-1"], False)])
        self.assertEqual(ec2.instances["i-2"][1], "running")
        self.assertEqual(len(self.sent), 1)

    def test_no_match_is_quiet_and_sends_nothing(self):
        ec2 = StubEc2({"i-2": ("other", "running")})
        result = self.run_with(ec2)
        self.assertEqual(result["terminated"], [])
        self.assertEqual(ec2.terminate_calls, [])
        self.assertEqual(self.sent, [])

    def test_second_run_is_a_no_op(self):
        ec2 = StubEc2({"i-1": ("appr-1", "running")})
        self.run_with(ec2)
        result = self.run_with(ec2)
        self.assertEqual(result["already_terminated"], ["i-1"])
        self.assertEqual(len(ec2.terminate_calls), 1)

    def test_refused_terminate_alerts_and_fails(self):
        ec2 = StubEc2({"i-1": ("appr-1", "running")}, terminate_error="UnauthorizedOperation")
        with self.assertRaises(deadline.Refused):
            self.run_with(ec2)
        self.assertIn("UnauthorizedOperation", self.sent[0])

    def test_not_terminated_in_time_alerts_and_fails(self):
        ec2 = StubEc2({"i-1": ("appr-1", "running")}, sticks=True)
        with self.assertRaises(deadline.Refused):
            self.run_with(ec2, remaining=lambda: 1_000)
        self.assertIn("not terminated", self.sent[0])

    def test_wrong_tag_key_or_bad_id_is_refused(self):
        ec2 = StubEc2({"i-1": ("appr-1", "running")})
        for event in ({"approval_id": "appr-1", "tag_key": "Name"}, {"tag_key": "tickr-approval"},
                      {"approval_id": "a b", "tag_key": "tickr-approval"}, None):
            with self.assertRaises(deadline.Refused):
                self.run_with(ec2, event=event)
        self.assertEqual(ec2.terminate_calls, [])

    def test_dry_run_checks_permission_without_terminating(self):
        ec2 = StubEc2({"i-1": ("appr-1", "running")})
        result = self.run_with(ec2, event={**EVENT, "dry_run": True})
        self.assertEqual(result["dry_run_allowed"], ["i-1"])
        self.assertEqual(ec2.instances["i-1"][1], "running")

    def test_telegram_failure_is_logged_by_type_only(self):
        mock.patch.stopall()
        with self.assertLogs(level="ERROR") as logs:
            self.assertFalse(deadline.send_telegram("x", StubSecrets(), SETTINGS))
        self.assertEqual(logs.output, ["ERROR:root:telegram alert not sent: ClientError"])


if __name__ == "__main__":
    unittest.main()
