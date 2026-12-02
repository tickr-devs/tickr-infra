# tickr-infra: rules for agents

Terraform of the Tickr servers (bot, web, account settings). Split out of tickr-devs/Tickr on
2026-11-27. Siblings: `tickr-bot` (bot, API, model; builds the bot image), `tickr-web` (web app;
`web/deploy/ship.sh` reads this repo's `ops/aws/web` outputs), `tickr-ios` (Apple apps).

## Hard rules

1. **Applying is the owner's.** Agents never run `terraform apply`, `destroy` or `import` and never
   start a paid machine; every change that costs money states the monthly sum and waits for his yes.
2. **Secrets are never read, printed, logged or committed.** No tfstate, tfvars, keys or personal
   data (alert_email) in the repo. Never print the process environment (`env`, `printenv`,
   `set -x` in a shell that sees a secret).
3. **Every number has a description.** Every variable says what it is, its unit and who reads it.
4. **One source per value across repos.** The uids must equal the image users of tickr-bot
   (`server-image.yml` TICKR_UID/GID) and tickr-web (`web/Dockerfile` USER); CI job `server-uids`
   checks both against their main branches. The OIDC trust (`github_repo` in `ops/aws/bot`) names
   tickr-bot in the immutable owner@id/name@id form.
5. **Never weaken protections** (prevent_destroy, termination protection, deletion policies) to
   make a plan pass.
6. **No chat in the repository.** Code, config, comments, tests, scripts and docs never quote a chat or a person (in any language), never attribute a choice to someone with a date ("owner 2026-11-20", "the owner asked", "owner-approved"), and never name a thread, message id or reviewer letter (cmsg_…, claude-NNN, codex-NNN, "Codex said", "Fable on #N"). A comment says what the code does and why in technical terms; a decision log states the decision itself in neutral words. `.github/scripts/check_no_chat.py` enforces this in CI.

## How we work

- Work on a branch, open a pull request, keep it small. The `claude-review` workflow reviews
  every head of a non-draft pull request from a branch of this repository and, when it approves,
  approves and queues that head; agent sessions never merge or queue their own pull requests.
- Releases: Actions > release after each apply (semver tag), so the tag says what runs in AWS.
- Write code, comments, commits and docs in English. The owner reads Russian in chat.
