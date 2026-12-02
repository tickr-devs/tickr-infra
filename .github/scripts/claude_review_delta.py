"""Whether a review may cover only the changes since the last review: claude_review.py's choice
between a full review and a delta review.

The record of a review is one line that the review job of .github/workflows/claude-review.yml
prints to its own log after it has posted the review:

    claude-review-record pr=<number> head=<commit> base=<branch> merge-base=<commit> model=<id>

The collect step of the next run takes the newest successful review job of that workflow's
pull_request_target runs on the pull request's branch, reads its log through the Actions API
and keeps the record only when exactly one such line names this pull request (`record`, run
as `claude_review_delta.py record <number>` with the log on standard input). Only the base
branch's workflow runs in those jobs, so a branch of the repository cannot write the record; a
second matching line (printed text that imitates it) makes the record void. The collect step
writes it to REVIEW_DIR/previous.json, the current base branch and merge base to
REVIEW_DIR/base.json, and, when the head is strictly ahead of the recorded head, the changes
between them to REVIEW_DIR/delta.patch.

A delta review needs all of it (`delta_base`): the delta patch, a record of an earlier commit of
this pull request (not the head itself, which gets a full review when reviewed again), the same
base branch and merge base (so the pull request's diff holds nothing the earlier review did not
see), and the same model as now (a review by the critical-path model must see the whole change).
Anything else is a full review.

Kept apart from claude_review.py, with the standard library only, so that
test_claude_review_delta.py can check it without the Claude Agent SDK installed.
"""

from __future__ import annotations

import json
import re
import sys

# A full commit id as GitHub writes it: 40 lowercase hexadecimal digits.
COMMIT_ID = re.compile(r"[0-9a-f]{40}")
# The record line, after the timestamp that the Actions log puts in front of every line.
RECORD = re.compile(
    r"^(?:[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z )?"
    r"claude-review-record pr=(?P<pr>[0-9]+) head=(?P<commit>[0-9a-f]{40}) "
    r"base=(?P<base>\S+) merge-base=(?P<merge_base>[0-9a-f]{40}) "
    r"model=(?P<model>claude-[a-z0-9-]+)$"
)


def record(log: str, pr: str) -> dict[str, str]:
    """The review record in a review job's log for pull request `pr`, or {} unless exactly one
    record line is in the log and it names that pull request."""
    found = [m for m in map(RECORD.match, log.splitlines()) if m is not None]
    if len(found) != 1 or found[0]["pr"] != pr:
        return {}
    return {key: found[0][key] for key in ("commit", "base", "merge_base", "model")}


def delta_base(
    previous: object, current: object, head: str, model: str, delta_exists: bool
) -> str | None:
    """The commit of the last review when this review may cover only the changes since it, or
    None for a full review. `previous` is the record, `current` the base branch and merge base
    of this run ({"base", "merge_base"})."""
    if not delta_exists or not isinstance(previous, dict) or not isinstance(current, dict):
        return None
    commit = previous.get("commit")
    if not isinstance(commit, str) or not COMMIT_ID.fullmatch(commit) or commit == head:
        return None
    if previous.get("model") != model:
        return None
    for key in ("base", "merge_base"):
        value = current.get(key)
        if not isinstance(value, str) or not value or previous.get(key) != value:
            return None
    return commit


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] != "record":
        raise SystemExit("usage: claude_review_delta.py record <pull request number>")
    print(json.dumps(record(sys.stdin.read(), sys.argv[2])))
