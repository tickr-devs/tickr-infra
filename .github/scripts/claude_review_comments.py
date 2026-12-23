"""Keeps the pull request comments the reviewer may read: those of this workflow's bot and of
people who can push to the repository. Anyone can comment on a public pull request, and everything
else is dropped here.

Run by .github/workflows/claude-review.yml: one JSON object per comment on standard input, each
with the `author` login (null for a deleted account) and the time `at`; a JSON array of the kept
ones, oldest first, on standard output.

The right to push is asked from GitHub for each author. A comment's own author_association does not
answer it: read with the workflow's token, a member whose organization membership is private is
reported as CONTRIBUTOR, the same as a stranger with one merged pull request.

The standard library only, so that test_claude_review_comments.py can check it.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from collections.abc import Callable

# The account this workflow posts its own reviews and comments as.
WORKFLOW_BOT = "github-actions[bot]"
# The permission levels that can push. GitHub reports the maintain role as "write" and triage as
# "read"; everyone has "read" on a public repository.
PUSH_PERMISSIONS = frozenset({"admin", "write"})


def trusted_comments(
    comments: list[dict[str, object]], permission: Callable[[str], str]
) -> list[dict[str, object]]:
    """The comments of trusted authors, oldest first. `permission` gives an author's permission
    level on the repository and is called once per author, never for the workflow's bot."""
    levels: dict[str, str] = {}
    kept = []
    for comment in comments:
        author = comment["author"]
        if not isinstance(author, str):
            continue
        if author != WORKFLOW_BOT:
            if author not in levels:
                levels[author] = permission(author)
            if levels[author] not in PUSH_PERMISSIONS:
                continue
        kept.append(comment)
    return sorted(kept, key=lambda comment: str(comment["at"]))


def read_permission(login: str) -> str:
    """The author's permission level, or "none" for an account GitHub no longer knows. Any other
    failure ends the run: a review that silently misses the authors' answers is worse than none."""
    path = f"repos/{os.environ['GH_REPO']}/collaborators/{login}/permission"
    answer = subprocess.run(
        ["gh", "api", path, "--jq", ".permission"], capture_output=True, text=True
    )
    if answer.returncode == 0:
        return answer.stdout.strip()
    if "(HTTP 404)" in answer.stderr:
        return "none"
    raise SystemExit(f"cannot read the permission of {login}: {answer.stderr.strip()}")


def main() -> None:
    comments = [json.loads(line) for line in sys.stdin if line.strip()]
    kept = trusted_comments(comments, read_permission)
    print(f"{len(kept)} of {len(comments)} earlier comments are by trusted authors", file=sys.stderr)
    json.dump(kept, sys.stdout)


if __name__ == "__main__":
    main()
