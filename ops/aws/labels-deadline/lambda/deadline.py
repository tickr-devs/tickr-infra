"""Deadline for a one-time labels machine: terminate every instance tagged with one approval id.

Invoked once by a one-time EventBridge Scheduler entry the owner arms before run-instances. Input:

    {"approval_id": "<id>", "tag_key": "tickr-approval"}            terminate and verify
    {"approval_id": "<id>", "tag_key": "tickr-approval", "dry_run": true}   check IAM only

Idempotent: a second run finds the instances terminated (or gone) and changes nothing. No match
is logged and is not an error. Any failure is sent to Telegram and raised, so the invocation
fails (Lambda's async retries run it again, and the Errors alarm mails the owner).

Configuration (environment, set by Terraform): TAG_KEY, SECRET_ID, POLL_SECONDS,
MARGIN_SECONDS, HTTP_TIMEOUT_SECONDS. The secret holds TICKR_TELEGRAM_BOT_TOKEN and
TICKR_TELEGRAM_CHAT_ID; their values are never logged.
"""

import json
import logging
import os
import re
import time
import urllib.parse
import urllib.request

log = logging.getLogger()
log.setLevel(logging.INFO)

# Tag values EC2 accepts that we also accept as an approval id (letters, digits, . _ : - only).
APPROVAL_ID = re.compile(r"^[A-Za-z0-9._:-]{1,128}$")
TERMINATED = "terminated"
MS_PER_SECOND = 1000


class Refused(Exception):
    """The deadline could not be enforced; the message names the one cause."""


def _settings():
    return {
        "tag_key": os.environ["TAG_KEY"],
        "secret_id": os.environ["SECRET_ID"],
        "poll_seconds": int(os.environ["POLL_SECONDS"]),
        "margin_seconds": int(os.environ["MARGIN_SECONDS"]),
        "http_timeout_seconds": int(os.environ["HTTP_TIMEOUT_SECONDS"]),
    }


def _matching(ec2, tag_key, approval_id):
    """Instance id -> state of every instance carrying tag_key=approval_id (any state)."""
    found = {}
    pages = ec2.get_paginator("describe_instances").paginate(
        Filters=[{"Name": f"tag:{tag_key}", "Values": [approval_id]}]
    )
    for page in pages:
        for reservation in page["Reservations"]:
            for instance in reservation["Instances"]:
                found[instance["InstanceId"]] = instance["State"]["Name"]
    return found


def _error_code(exc):
    return getattr(exc, "response", {}).get("Error", {}).get("Code", type(exc).__name__)


def enforce(event, remaining_ms, ec2, settings, sleep=time.sleep):
    """Terminate and verify. Returns a summary; raises Refused on any failure."""
    tag_key = event.get("tag_key") if isinstance(event, dict) else None
    approval_id = event.get("approval_id") if isinstance(event, dict) else None
    dry_run = event.get("dry_run", False) if isinstance(event, dict) else False
    if tag_key != settings["tag_key"]:
        raise Refused(f"input tag_key must be {settings['tag_key']}")
    if not isinstance(approval_id, str) or not APPROVAL_ID.match(approval_id):
        raise Refused("input approval_id missing or not a valid tag value")
    if dry_run is not True and dry_run is not False:
        raise Refused("input dry_run must be true or false")

    found = _matching(ec2, tag_key, approval_id)
    live = sorted(i for i, state in found.items() if state != TERMINATED)
    log.info("approval %s: matched %s", approval_id, found or "no instance")
    if not live:
        return {"approval_id": approval_id, "terminated": [], "already_terminated": sorted(found)}

    if dry_run:
        try:
            ec2.terminate_instances(InstanceIds=live, DryRun=True)
        except Exception as exc:  # DryRunOperation is the success answer of a dry run.
            if _error_code(exc) == "DryRunOperation":
                return {"approval_id": approval_id, "dry_run_allowed": live}
            raise Refused(f"dry-run terminate of {live} refused: {_error_code(exc)}") from None
        raise Refused("dry-run terminate returned without DryRunOperation")

    try:
        ec2.terminate_instances(InstanceIds=live)
    except Exception as exc:
        raise Refused(f"terminate of {live} failed: {_error_code(exc)}") from None
    log.info("approval %s: terminate sent for %s", approval_id, live)

    # Poll until every match is terminated (or gone from describe), inside the Lambda timeout.
    while True:
        try:
            still = {
                i: s for i, s in _matching(ec2, tag_key, approval_id).items() if s != TERMINATED
            }
        except Exception as exc:
            raise Refused(f"describe after terminate failed: {_error_code(exc)}") from None
        if not still:
            return {"approval_id": approval_id, "terminated": live}
        if remaining_ms() < (settings["poll_seconds"] + settings["margin_seconds"]) * MS_PER_SECOND:
            raise Refused(f"not terminated before the Lambda timeout: {still}")
        sleep(settings["poll_seconds"])


def send_telegram(text, secrets, settings):
    """Sends one message; logs only the failure's type, never the token or the URL."""
    try:
        value = json.loads(secrets.get_secret_value(SecretId=settings["secret_id"])["SecretString"])
        token = value["TICKR_TELEGRAM_BOT_TOKEN"]
        chat = value["TICKR_TELEGRAM_CHAT_ID"]
        body = urllib.parse.urlencode({"chat_id": chat, "text": text}).encode()
        request = urllib.request.Request(
            f"https://api.telegram.org/bot{token}/sendMessage", data=body, method="POST"
        )
        with urllib.request.urlopen(request, timeout=settings["http_timeout_seconds"]):
            pass
        return True
    except Exception as exc:
        log.error("telegram alert not sent: %s", type(exc).__name__)
        return False


def run(event, remaining_ms, ec2, secrets, settings, sleep=time.sleep):
    approval = event.get("approval_id") if isinstance(event, dict) else None
    try:
        result = enforce(event, remaining_ms, ec2, settings, sleep)
    except Exception as exc:
        cause = str(exc) if isinstance(exc, Refused) else f"unexpected {type(exc).__name__}"
        log.error("labels deadline FAILED for approval %s: %s", approval, cause)
        send_telegram(f"Tickr labels deadline FAILED (approval {approval}): {cause}", secrets, settings)
        raise Refused(cause) from None
    log.info("labels deadline result: %s", json.dumps(result))
    if result.get("terminated"):
        # The in-guest stop should have ended the machine before the deadline; say it did not.
        send_telegram(
            f"Tickr labels deadline terminated {result['terminated']} (approval {approval}).",
            secrets,
            settings,
        )
    return result


def handler(event, context):
    import boto3  # The Lambda runtime provides boto3; tests call run() with stubs.

    return run(
        event,
        context.get_remaining_time_in_millis,
        boto3.client("ec2"),
        boto3.client("secretsmanager"),
        _settings(),
    )
