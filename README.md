# tickr-infra

Terraform of the Tickr servers in AWS (account 407384449055, us-east-1), split out of
tickr-devs/Tickr on 2026-11-27 with its history:

| Folder | What |
|---|---|
| `ops/aws/bot` | the bot server (api.tickr.bot), its data disk, the release image registry and the GitHub OIDC role tickr-bot pushes images with |
| `ops/aws/web` | the tickr.bot web server, its bucket and SES |
| `ops/aws/account` | account-wide settings |
| `ops/github` | the owner's script that stores the Claude subscription token for the pull request reviews |

The training stack (`ops/aws/training`) stays in tickr-bot next to the research code it runs.
Each folder's README says how to apply it. Applying is always the owner's step on his Mac; CI only
checks formatting, `terraform validate` and that each server's uid matches its image's user.

## What pays for the pull request reviews

The organization variable `CLAUDE_REVIEW_BILLING` (GitHub > tickr-devs > Settings > Secrets and
variables > Actions > Variables) chooses for all four repositories, from the next review on:

| Value | Who pays |
|---|---|
| `api`, or no variable | the Claude API account |
| `subscription` | the Claude subscription whose token `ops/github/claude-review-token.sh` stored |

Any other value (`Subscription` too), or `subscription` without a stored token, is refused: every
review fails, with that cause in its log, until the variable is fixed.

The footer of each review says which one paid. A review never falls back to the other source: when
the chosen one has run out, the review fails and the pull request stays out of the merge queue.
Change the value, then add the label `claude-review` to the pull request to run its review again.
The subscription token is valid for one year; run the script again with a new one before that.

## Which models review

`.github/scripts/claude_review.py` names a model family for critical changes and one for the rest,
never a version. Each review asks the Claude API for the models it can use and takes the newest
version of the family; the review's footer names it. When that list cannot be read, the footer says
why, and the version is the newest one the pinned Claude Agent SDK knows.

## License

All rights reserved; see [LICENSE](LICENSE).
