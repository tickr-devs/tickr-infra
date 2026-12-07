"""The note that turns a re-review into a review of what changed since the last one.

The workflow writes previous-head.txt and delta.patch into the review input only when the tickr-
merge App reviewed an earlier head of the pull request (approved it, or recorded that changes were
requested), the pull request still has the base branch of that review, the current merge base is
that review's merge base or descends from it, and that head is an ancestor of the current one. A
changed base branch (edited, or retargeted when a stacked base branch is deleted), a base branch
rewritten under its name, a force push of the head, or any failure gives a full review. Only the
App's own reviews count: no workflow or person can post as it, so the record cannot be forged by a
branch. The full diff and the full list of changed files stay in the input, and the model is chosen
from all of them; the note only narrows where the review spends its reading.

When the commits since an approved head only bring in the base branch, same_change gives that head
and the head is approved without a model run (unchanged_outcome).

Kept apart from claude_review.py, with the standard library only, so that
test_claude_review_delta.py can check it without the Claude Agent SDK installed.
"""

from __future__ import annotations

import re
from pathlib import Path

from claude_review_usage import KEYS

# The earlier reviewed head, as written by the workflow.
PREVIOUS_FILE = "previous-head.txt"
# The change from that head to the current one.
DELTA_FILE = "delta.patch"
# The approved earlier head whose change this head repeats, as written by the workflow.
SAME_FILE = "same-change.txt"
# The model id in the result when no model ran; the workflow names such a review "Unchanged".
NO_MODEL = "none"
# A full commit id.
SHA = re.compile(rb"[0-9a-f]{40}")


def delta_note(review_dir: Path) -> str:
    """The re-review note for the prompt, or "" for a full review: when either file is missing,
    the earlier head is not a full commit id, or the delta is empty."""
    previous_file = review_dir / PREVIOUS_FILE
    delta_file = review_dir / DELTA_FILE
    if not previous_file.is_file() or not delta_file.is_file():
        return ""
    # Bytes, never decoded: a diff may carry a file's raw non-UTF-8 bytes, and odd content in
    # either file must give a full review, not a failed job.
    previous = previous_file.read_bytes().strip()
    if not SHA.fullmatch(previous) or not delta_file.read_bytes().strip():
        return ""
    return (
        f"An earlier head of this pull request, {previous.decode()}, was already reviewed; that "
        f"review's comments are in {review_dir}/comments.json. {review_dir}/{DELTA_FILE} is the "
        "change from that head to this one. Review that change in full. The rest of diff.patch was "
        "covered by the earlier review: read it only where the change affects it or an earlier "
        "comment needs checking, and do not raise again what that review already settled. Raise "
        "a new problem outside that change only when it is a bug, a security issue or a broken "
        "hard rule of the repository that the earlier review missed. The verdict is still for the "
        "whole pull request at this head.\n\n"
    )


def same_change(review_dir: Path) -> str | None:
    """The approved earlier head when this head carries the same change as it, or None.

    The workflow writes SAME_FILE only when the tickr-merge App approved an earlier head that is
    an ancestor of this one, the base branch is the one of that approval and descends from its
    merge base, the run was not asked for by the label claude-review, and the pull request's diff
    has the same patch id (git patch-id --verbatim, whitespace included) at both heads: the
    commits since the approval only bring in the base branch, which was reviewed in its own pull
    requests. Then the head is approved without a model run. Anything else in the file gives None,
    and so a review."""
    same_file = review_dir / SAME_FILE
    if not same_file.is_file():
        return None
    previous = same_file.read_bytes().strip()
    if not SHA.fullmatch(previous):
        return None
    return previous.decode()


def unchanged_outcome(previous: str) -> dict[str, object]:
    """The review result for a head that carries the same change as the approved `previous`, in
    the shape claude_review.py writes: approved, no comments, no model run, no cost."""
    return {
        "verdict": "approve",
        "summary": (
            f"Same change as {previous}, which this review approved; the commits since then only "
            "bring in the base branch. Not reviewed again."
        ),
        "comments": [],
        "replies": [],
        "resolved": [],
        "model": NO_MODEL,
        "route": "same change as the approved head",
        "cost_usd": 0.0,
        "turns": 0,
        "tokens": dict.fromkeys(KEYS, 0),
    }
