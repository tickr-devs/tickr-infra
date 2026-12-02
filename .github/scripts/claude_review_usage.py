"""The tokens a review used, summed over its runs (the triage, when there was one, and the
review), for the footer of the posted review: claude_review.py passes the `usage` of every
ResultMessage it saw.

The four counts are the ones the Claude API reports for every request: new input, input written
to the prompt cache, input read from the cache, and output. A run whose usage is missing or lacks
one of them makes the total unknown (None) rather than an undercount; so does a triage that was
called but ended without a result (triage_usages).

Kept apart from claude_review.py, with the standard library only, so that
test_claude_review_usage.py can check it without the Claude Agent SDK installed.
"""

from __future__ import annotations

# The usage keys summed, in the order the footer shows them.
KEYS = ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens")


def total_tokens(usages: list[object]) -> dict[str, int] | None:
    """The sum of each key over all runs, or None when there is no run or any run's usage is not a
    dict holding every key as a non-negative integer."""
    if not usages:
        return None
    total = dict.fromkeys(KEYS, 0)
    for usage in usages:
        if not isinstance(usage, dict):
            return None
        for key in KEYS:
            value = usage.get(key)
            if not isinstance(value, int) or isinstance(value, bool) or value < 0:
                return None
            total[key] += value
    return total


def triage_usages(called: bool, usages: list[object]) -> list[object]:
    """The usage entries the triage adds to the total: none when it was not called, the usage of
    each result it left, and a missing usage (None) when it was called but left no result, so that
    total_tokens reports the total as unknown instead of the review's tokens alone."""
    if not called:
        return []
    return usages or [None]
