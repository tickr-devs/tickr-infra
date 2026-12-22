#!/usr/bin/env bash
# Stores the Claude subscription token for the pull request reviews, in all four repositories.
#
# Run on the owner's Mac, signed in to `gh` as an administrator of the repositories, with the token
# printed by `claude setup-token` at hand (it is valid for one year; run this again with a new one).
# The token is typed into a hidden prompt and handed to `gh` on standard input: it is never printed,
# written to a file or put in a command line. `claude` checks it once before it is stored.
#
# Each repository gets an environment `claude-review` that only its main branch may use, and the
# secret goes there. The rule is in place and checked before the secret is stored, so a workflow
# changed on another branch can never read it. Nothing switches to the subscription here: the
# organization variable CLAUDE_REVIEW_BILLING does that (.github/workflows/claude-review.yml).
set -euo pipefail

ORG=tickr-devs
REPOSITORIES="tickr-infra tickr-bot tickr-web tickr-ios"
# The environment and the secret that .github/workflows/claude-review.yml reads.
ENVIRONMENT=claude-review
SECRET=CLAUDE_CODE_OAUTH_TOKEN
# The only branch whose runs may read the secret. A pull_request_target run has the default branch
# as its ref, so the reviews of all pull requests are admitted.
BRANCH=main
# How a token of `claude setup-token` starts; an API key or a cut-off paste does not.
TOKEN_PREFIX=sk-ant-oat
# Seconds to wait for a further line of the same paste.
PASTE_SECONDS=1

for command in gh claude; do
  if ! command -v "$command" > /dev/null; then
    echo "$command is not installed or not in PATH; nothing was changed." >&2
    exit 1
  fi
done

printf 'Paste the token from "claude setup-token" (it stays hidden), then press Enter: '
IFS= read -rs token
# A narrow terminal wraps the token, so a paste can hold several lines: join what is waiting.
while IFS= read -rs -t "$PASTE_SECONDS" more && [ -n "$more" ]; do token="$token$more"; done
printf '\n'
case "$token" in
  *[[:space:]]*) echo "The pasted text contains spaces; nothing was changed." >&2; exit 1 ;;
  "$TOKEN_PREFIX"?*) ;;
  *) echo "That is not a token of claude setup-token; nothing was changed." >&2; exit 1 ;;
esac

# One short request, so that a cut-off or revoked token is never stored. The environment is emptied
# first: another credential or a cloud-provider switch exported in this shell would be used instead
# of the token. Claude's own message says why a check failed; it does not contain the token.
echo "Checking the token with one short request..."
if ! answer=$(printf '%s\n' "$token" | env -i HOME="$HOME" PATH="$PATH" \
    bash -c 'IFS= read -r CLAUDE_CODE_OAUTH_TOKEN; export CLAUDE_CODE_OAUTH_TOKEN
      exec claude -p "Answer with the word ok." --setting-sources "" < /dev/null' 2>&1); then
  echo "The check failed, nothing was changed. Claude said: $answer" >&2
  exit 1
fi

for name in $REPOSITORIES; do
  repo="$ORG/$name"
  policies="repos/$repo/environments/$ENVIRONMENT/deployment-branch-policies"
  gh api -X PUT "repos/$repo/environments/$ENVIRONMENT" --silent --input - <<'JSON'
{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
JSON
  allowed=$(gh api "$policies" --jq '[.branch_policies[] | "\(.type):\(.name)"] | join(" ")')
  if [ -z "$allowed" ]; then
    gh api -X POST "$policies" -f name="$BRANCH" -f type=branch --silent
    allowed=$(gh api "$policies" --jq '[.branch_policies[] | "\(.type):\(.name)"] | join(" ")')
  fi
  if [ "$allowed" != "branch:$BRANCH" ]; then
    echo "$repo: environment $ENVIRONMENT admits \"$allowed\", not only $BRANCH; no secret stored." >&2
    exit 1
  fi
  printf '%s' "$token" | gh secret set "$SECRET" --repo "$repo" --env "$ENVIRONMENT"
  echo "$repo: stored, readable from $BRANCH only"
done
echo "Done. Reviews use the subscription once CLAUDE_REVIEW_BILLING is \"subscription\"."
