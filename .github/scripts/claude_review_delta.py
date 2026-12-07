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

Kept apart from claude_review.py, with the standard library only, so that
test_claude_review_delta.py can check it without the Claude Agent SDK installed.
"""

from __future__ import annotations

import re
from pathlib import Path

# The earlier reviewed head, as written by the workflow.
PREVIOUS_FILE = "previous-head.txt"
# The change from that head to the current one.
DELTA_FILE = "delta.patch"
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
