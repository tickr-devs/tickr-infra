"""Which model reviews a pull request: the decision behind claude_review.py's choose_model.

The label claude-review-critical, or a changed path matching a pattern in the base branch's
.github/claude-review-critical.txt, gives the critical-path model without a triage
(decide_without_triage). Otherwise the triage's answer decides, and only an explicit
`critical: false` gives the default model; a failed triage, true, or a missing or non-boolean
answer gives the critical-path model (decide_from_triage). `choose` puts the two together and
runs the triage only when it is needed; a triage that raises anything, SystemExit included,
counts as failed.

Kept apart from claude_review.py, with the standard library only, so that
test_claude_review_route.py can check it without the Claude Agent SDK installed.
"""

from __future__ import annotations

from collections.abc import Awaitable, Callable
from fnmatch import fnmatchcase


def load_patterns(text: str) -> list[str]:
    """The patterns of a critical-paths file: one per line; blank lines and lines starting with
    "#" are skipped, surrounding spaces removed."""
    return [
        line.strip()
        for line in text.splitlines()
        if line.strip() and not line.strip().startswith("#")
    ]


# Starts a pattern that takes paths out of the critical ones (for example "!ops/*.md").
EXCLUDE = "!"


def critical_paths(paths: list[str], patterns: list[str]) -> list[str]:
    """The changed paths that match a pattern and no exclusion, in their order. Matching is
    case-sensitive and a "*" also matches "/", so "src/tickr/broker/*" covers every file below
    that folder. A pattern starting with "!" is an exclusion: a path it matches is not critical,
    whatever other pattern also matches it, so documentation inside a critical folder can be left
    to the triage. An exclusion only narrows the list; with no other pattern it matches nothing."""
    includes = [p for p in patterns if not p.startswith(EXCLUDE)]
    excludes = [p[len(EXCLUDE):] for p in patterns if p.startswith(EXCLUDE)]
    return [
        path
        for path in paths
        if any(fnmatchcase(path, p) for p in includes)
        and not any(fnmatchcase(path, p) for p in excludes)
    ]


def decide_without_triage(
    forced: str, matched: list[str], critical_model: str
) -> tuple[str, str] | None:
    """The model and the reason when no triage is needed: the label (forced is "true") or a
    critical path. None when the triage decides. A forced value other than "true" or "false"
    is refused."""
    if forced not in ("true", "false"):
        raise ValueError(f"REVIEW_FORCE_CRITICAL must be true or false, got {forced!r}")
    if forced == "true":
        return critical_model, "label claude-review-critical"
    if matched:
        return critical_model, f"changes a critical path ({matched[0]})"
    return None


def decide_from_triage(
    answer: object, critical_model: str, default_model: str
) -> tuple[str, str]:
    """The model and the reason from `answer`: the triage's structured answer, or None when the
    triage failed. Only an answer whose `critical` is exactly False gives the default model; a
    failure, True, a missing or non-boolean `critical` all give the critical model."""
    if not isinstance(answer, dict):
        return critical_model, "the triage failed"
    reason = f"triage: {answer.get('reason')}"
    if answer.get("critical") is False:
        return default_model, reason
    return critical_model, reason


async def choose(
    forced: str,
    changed: list[str],
    patterns: list[str],
    triage: Callable[[], Awaitable[object]],
    log: Callable[[str], None],
    critical_model: str,
    default_model: str,
) -> tuple[str, str]:
    """The model and the reason for a pull request whose changed paths are `changed`. `triage`
    is called only when neither the label nor a critical path decides; it returns the triage's
    structured answer. Any exception or SystemExit from it is logged and gives the critical model.
    A forced value other than "true" or "false" is refused with ValueError."""
    early = decide_without_triage(forced, critical_paths(changed, patterns), critical_model)
    if early is not None:
        return early
    try:
        answer = await triage()
    except (Exception, SystemExit) as error:  # noqa: BLE001 - any triage failure falls back
        log(f"triage failed ({type(error).__name__}: {error}); reviewing with {critical_model}")
        answer = None
    return decide_from_triage(answer, critical_model, default_model)
