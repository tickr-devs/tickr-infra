"""What pays for a review: the Claude API account or the owner's Claude subscription.

The organization variable CLAUDE_REVIEW_BILLING chooses, for every repository at once: "api" (also
when it is unset) or "subscription". Any other value is refused. With "api" the run signs in
through workload identity federation; with "subscription" it uses CLAUDE_CODE_OAUTH_TOKEN, the
long-lived token of `claude setup-token`. There is no fallback from one to the other: a source
that has run out fails the review, and nothing is approved.

Only the chosen credential is left in the environment the Claude process inherits. The Claude CLI
picks a credential by its own order of precedence when it finds several, so a leftover one could
charge the other source.

Kept apart from claude_review.py, with the standard library only, so that
test_claude_review_billing.py can check it without the Claude Agent SDK installed.
"""

from __future__ import annotations

from collections.abc import MutableMapping

API = "api"
SUBSCRIPTION = "subscription"

# The subscription's token. Messages name this variable, never its value.
TOKEN = "CLAUDE_CODE_OAUTH_TOKEN"
# The variables that sign the Claude CLI in through workload identity federation.
FEDERATION = (
    "ANTHROPIC_FEDERATION_RULE_ID",
    "ANTHROPIC_SERVICE_ACCOUNT_ID",
    "ANTHROPIC_WORKSPACE_ID",
    "ANTHROPIC_ORGANIZATION_ID",
    "ANTHROPIC_IDENTITY_TOKEN_FILE",
)


def select_billing(environ: MutableMapping[str, str]) -> str:
    """The billing source named by REVIEW_BILLING, after removing the other source's credentials
    from `environ`. An unknown source, or a subscription without its token, is a ValueError. The
    value is compared exactly. The workflow's own comparison, which picks the environment and the
    token, ignores case; a value in another case is refused here."""
    billing = environ.get("REVIEW_BILLING") or API
    if billing == API:
        environ.pop(TOKEN, None)
        return billing
    if billing != SUBSCRIPTION:
        raise ValueError(
            f"CLAUDE_REVIEW_BILLING must be {API} or {SUBSCRIPTION}, got {billing!r}"
        )
    if not environ.get(TOKEN, "").strip():
        raise ValueError(
            f"CLAUDE_REVIEW_BILLING is {SUBSCRIPTION}, but the secret {TOKEN} is not set in this "
            "repository's environment claude-review"
        )
    for name in FEDERATION:
        environ.pop(name, None)
    return billing
