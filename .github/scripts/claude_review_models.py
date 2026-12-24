"""The newest released model of a family (claude-fable, claude-opus), from the Claude Models API.

claude_review.py names only families. At the start of a review the API is asked which models the
credential that pays for it can use, and the highest version of each family is taken, so a new
release is used from the next review on without a change here.

When the list cannot be read, or holds no model of a family, the family's name itself is used:
the Claude CLI accepts "fable" and "opus" as the newest version it knows, which is as recent as
the pinned Agent SDK. The review then still runs, and its footer names the cause.

Kept apart from claude_review.py, with the standard library only, so that
test_claude_review_models.py can check it without the Claude Agent SDK installed.
"""

from __future__ import annotations

import json
import re
import urllib.error
import urllib.request
from collections.abc import Callable, Iterable, Mapping

API_URL = "https://api.anthropic.com"
API_VERSION = "2026-10-21"
# The beta header that lets an OAuth token, not only an API key, read the model list.
OAUTH_BETA = "oauth-2025-04-20"
# The most models one page of the list may hold (the API's maximum), so one page is all of them.
PAGE_LIMIT = 1000
# Seconds one request may take before the list counts as unreadable.
REQUEST_SECONDS = 30

# claude-<family>-<major>[-<minor>][-<release date>]. Anything else after the version, such as a
# fast or preview variant, is not a plain release and does not match.
MODEL_ID = re.compile(r"claude-([a-z]+)-(\d{1,2})(?:-(\d{1,2}))?(?:-(\d{8}))?")


def newest(family: str, ids: Iterable[str]) -> str | None:
    """The id of the family's highest version, or None when the list has none. Of the same
    version, the id without a release date is preferred, then the later date."""
    found = []
    for model_id in ids:
        match = MODEL_ID.fullmatch(model_id)
        if match and match[1] == family:
            version = (int(match[2]), int(match[3] or 0))
            found.append((version, match[4] is None, match[4] or "", model_id))
    return max(found)[-1] if found else None


def pick(families: Iterable[str], list_ids: Callable[[], list[str]]) -> tuple[dict[str, str], str]:
    """The model to use for each family, and why any of them is the CLI's own newest version
    instead of a listed one ("" when none is). `list_ids` may fail in any way."""
    families = list(families)
    try:
        ids = list_ids()
    except Exception as error:  # noqa: BLE001 - any failure is reported and leaves the CLI's choice
        # The note is posted on the pull request, so it never carries the error's text: that can
        # repeat a request header, and with it the credential.
        status = f" {error.code}" if isinstance(error, urllib.error.HTTPError) else ""
        return {family: family for family in families}, (
            f"the model list could not be read ({type(error).__name__}{status})"
        )
    chosen = {family: newest(family, ids) for family in families}
    missing = [family for family, model in chosen.items() if model is None]
    note = f"the model list has no {' or '.join(missing)} model" if missing else ""
    return {family: model or family for family, model in chosen.items()}, note


def read_json(request: urllib.request.Request) -> dict[str, object]:
    with urllib.request.urlopen(request, timeout=REQUEST_SECONDS) as response:
        return json.load(response)


def exchange(identity_token: str, environ: Mapping[str, str], api_url: str = API_URL) -> str:
    """A short-lived Claude API token for a GitHub OIDC token. Each OIDC token can be exchanged
    only once, so this one must not be the one the Claude CLI is given."""
    body = {
        "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
        "assertion": identity_token,
        "federation_rule_id": environ["ANTHROPIC_FEDERATION_RULE_ID"],
        "organization_id": environ["ANTHROPIC_ORGANIZATION_ID"],
        "service_account_id": environ["ANTHROPIC_SERVICE_ACCOUNT_ID"],
        "workspace_id": environ["ANTHROPIC_WORKSPACE_ID"],
    }
    request = urllib.request.Request(
        f"{api_url}/v1/oauth/token",
        data=json.dumps(body).encode(),
        headers={"content-type": "application/json"},
    )
    return read_json(request)["access_token"]


def list_models(token: str, api_url: str = API_URL) -> list[str]:
    """The ids of every model the token can use."""
    request = urllib.request.Request(
        f"{api_url}/v1/models?limit={PAGE_LIMIT}",
        headers={
            "Authorization": f"Bearer {token}",
            "anthropic-version": API_VERSION,
            "anthropic-beta": OAUTH_BETA,
        },
    )
    page = read_json(request)
    if page["has_more"]:
        raise ValueError(f"the model list is longer than {PAGE_LIMIT}")
    return [model["id"] for model in page["data"]]
