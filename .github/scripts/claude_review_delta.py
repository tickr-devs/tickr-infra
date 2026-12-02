"""Whether a review may cover only the changes since the last review: claude_review.py's choice
between a full review and a delta review.

The workflow writes REVIEW_DIR/previous.json (the commit and model of the last review it
posted, or {}) and, only when that commit is an ancestor of the head, REVIEW_DIR/delta.patch
(the changes from that commit to the head). The last review covered the whole pull request up
to its commit, so the same model needs to read only what changed since, plus the earlier
comments. Anything else gives a full review: no delta.patch, no earlier review, the same head
again (the label asks for one more full pass), a different model (a review by the critical-path
model must see the whole change), or a previous.json that does not hold a full commit id.

Kept apart from claude_review.py, with the standard library only, so that
test_claude_review_delta.py can check it without the Claude Agent SDK installed.
"""

from __future__ import annotations

import re

# A full commit id as GitHub writes it: 40 lowercase hexadecimal digits.
COMMIT_ID = re.compile(r"[0-9a-f]{40}")


def delta_base(previous: object, head: str, model: str, delta_exists: bool) -> str | None:
    """The commit of the last review when this review may cover only the changes since it, or
    None for a full review."""
    if not delta_exists or not isinstance(previous, dict):
        return None
    commit = previous.get("commit")
    if not isinstance(commit, str) or not COMMIT_ID.fullmatch(commit) or commit == head:
        return None
    if previous.get("model") != model:
        return None
    return commit
