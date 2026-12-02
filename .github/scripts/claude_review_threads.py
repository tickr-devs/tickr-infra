"""The reviewer's own open threads: one thread per problem, across every head of a pull request.

The workflow writes open-threads.json into the review input: each review thread of the pull
request that is still unresolved and starts with a comment by this workflow, as
{"id": <first comment id>, "path": ..., "line": ..., "body": ...}. A problem already raised in one
of them is never raised again as a new comment; a re-review either says nothing more about it
(the thread stays open, and the summary names it) or adds a reply in that thread when it has
something new to say. The reply tool accepts only these ids, and the workflow checks them again
before posting.

Kept apart from claude_review.py, with the standard library only, so that
test_claude_review_threads.py can check it without the Claude Agent SDK installed.
"""

from __future__ import annotations

import json

# Appended after the repository's review instructions, so that it governs earlier problems.
THREAD_RULE = """
## Problems already raised

open-threads.json in the input folder lists this workflow's earlier line comments whose threads
are still unresolved (`id`, `path`, `line`, `body`); comments.json holds the replies to them. A
problem that one of these threads already raises is never recorded again with `comment_on_line`,
on any line, however the code moved. If it is still not fixed and nobody has answered the thread,
add nothing: the thread stays open, and the summary names it with its `id`. Use `add_to_thread`
only when there is something new about that same problem (a reply in the thread that does not
settle it, or a fix that fails in a new way), and say only the new part. `comment_on_line` is for
problems that no open thread raises. A "changes" verdict may rest on open threads alone.
"""


def open_thread_ids(text: str) -> frozenset[int]:
    """The first-comment ids in the content of open-threads.json. Anything that is not a list
    of objects with an integer `id` gives no ids, so no reply can be posted."""
    try:
        data = json.loads(text)
    except ValueError:
        return frozenset()
    if not isinstance(data, list):
        return frozenset()
    ids = set()
    for thread in data:
        if not isinstance(thread, dict):
            return frozenset()
        value = thread.get("id")
        if not isinstance(value, int) or isinstance(value, bool):
            return frozenset()
        ids.add(value)
    return frozenset(ids)


def reply_refusal(thread_id: object, open_ids: frozenset[int]) -> str | None:
    """Why a reply to `thread_id` is refused, or None when it is one of the open threads."""
    if not isinstance(thread_id, int) or isinstance(thread_id, bool):
        return "id must be an integer from open-threads.json"
    if thread_id not in open_ids:
        return f"{thread_id} is not an open thread of this workflow (see open-threads.json)"
    return None
