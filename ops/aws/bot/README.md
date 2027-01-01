# Bot server (AWS)

The owner's bot on one AWS server instead of the Mac (`docs/backlog.md` T15, plan
https://claude.ai/artifact/QhzoePqMNyeqFeYwUga59C). This directory is the first part: the machine,
its disks, address, secret, role, nightly snapshots and machine alarms. Later parts add the
runtime on it (secrets into memory, Caddy, the rendered systemd units, the heartbeat) and the
release image.

**Applying this stack starts a paid server.** Apply only after the owner's yes on a named sum.
The account budget in `ops/aws/training` (`monthly_budget_usd`) must be raised by the server's
monthly cost at the same time.

## What it creates

| Resource | Why |
|---|---|
| `aws_instance.bot` (`var.instance_type`, Ubuntu 24.04, IMDSv2, termination protection) | The bot, the API and the live feed. The smallest type that may fit (t3.small since 2026-11-27; CPU watched by an alarm, memory by `free -m` and `docker stats --no-stream` in the first sessions, a bot killed for memory reported by its watchdog); resizing is a change of `instance_type` alone, applied while flat (the apply stops and starts the server; disks and address stay). CPU credits `unlimited`: never throttled; CPU above t3's baseline is billed extra (at most about $0.05 per vCPU-hour). |
| `aws_ebs_volume.data` (gp3, encrypted, `prevent_destroy`) at `/srv/tickr/data` | The data folder: SQLite, archives, Webull token. Separate from the root disk so the server can be rebuilt without it. `data_disk_gb` (30 GB since 2026-11-27, 6.9 GB used then); grown online, never shrunk in place (below). |
| `aws_dlm_lifecycle_policy.data` | One snapshot a night at `snapshot_time_utc`, `snapshot_keep_days` kept. Crash-consistent (like pulling the power): SQLite recovers from its WAL, and the time is outside every session, when the bot is not running. The bot's own daily backup stays the consistent copy. |
| `aws_eip.bot` | Fixed address: the domain's A record at Namecheap and the Webull key binding. |
| `aws_security_group.bot` | Port 443 in, nothing else. No SSH: sessions through SSM. |
| `aws_secretsmanager_secret.bot_env` (`tickr-bot/env`) | The bot's credential variables, filled by the owner. A resource policy denies reading the value to every principal but the server role, account admins included (they can still write it, and change the policy on the record). This guards the API call only: anyone allowed to open an SSM session on the server gets a shell there and can read the value through the server role. CloudTrail records every session, so keep SSM session rights to the owner. |
| `aws_secretsmanager_secret.bot_apns` (`tickr-bot/apns`) | The Apple push key variables (`TICKR_APNS_KEY_ID`, `TICKR_APNS_TEAM_ID`, `TICKR_APNS_KEY`), with the same read policy. A separate secret because `tickr-bot/env` cannot be read back to add names to it; this one is written whole on its own. `tickr-secrets` merges both and refuses a name present in both; while it has no value the server runs without push. |
| `aws_secretsmanager_secret.bot_massive` (`tickr-bot/massive`) | The Massive key (`MASSIVE_API_KEY`), with the same read policy as `tickr-bot/env`, for the same reason as `tickr-bot/apns`: written whole on its own. `tickr-secrets` merges it; a name also in `tickr-bot/env` must hold the same value. About $0.40 a month. |
| `aws_iam_role.bot` | SSM sessions, read of those three secrets, `tickr-auth/env` and `tickr-keys/env` (below), one CloudWatch namespace (`Tickr/Bot`). Denied all SSM parameters. |
| Alarms `tickr-bot-system-check`, `tickr-bot-instance-check` | AWS hardware failure: the server is recovered onto new hardware and the owner is mailed. Operating system hung: mail only (a reboot is the owner's call while a position may be open). |
| Alarm `tickr-bot-cpu-surplus-charged` | Any hour in which CPU above the t3 baseline was billed: the signal to resize on measured load. About 0.10 USD a month (one standard alarm). |
| Metadata: hop limit 1 and `tickr-imds-block.service` | Only root's host units (secrets, heartbeat, image pull) reach the server role; the containers' accounts (host networking, uids `service_uid`, `auth_uid` and `keys_uid`) are refused the metadata address. |

The training stack stays separate: the research user's rights cover only machines tagged
`tickr:role=training`, and the training machine role is denied every secret except Massive's.

## Apply (owner, on the Mac)

```sh
export AWS_PROFILE=tickr
cd ~/Development/tickr-infra/ops/aws/bot
terraform init
terraform apply -var alert_email='you@example.com'
```

Confirm the e-mail from AWS Notifications once. Commit `.terraform.lock.hcl` after the first
`terraform init`.

## Fill the secret (owner, on the Mac)

This secret is the first server's. A further user's server leaves its own empty: its market key,
Apple push key and off-server alarm secrets are enough ("A server for another user").

One JSON object, variable name to value, with the names the bot reads (`config/bot.toml`): the
active environment's Webull app key and secret, `TICKR_TELEGRAM_BOT_TOKEN`,
`TICKR_TELEGRAM_CHAT_ID` (Telegram is this server's main alert channel, tickr-bot `[alerts]
main_channel`; preflight refuses without both), and the Massive key when the live feed needs it. The
Apple push key has its own secret (below). Write it from a file that never enters the repo, then
delete the file:

```sh
aws secretsmanager put-secret-value --secret-id tickr-bot/env --secret-string file://bot-env.json
rm -P bot-env.json
```

Never paste a value into a chat, a commit or a shell history.

If the server already runs (the usual case: the apply creates the secret empty), load the new
value once in an SSM session: `sudo systemctl restart tickr-secrets` (a reboot does the same).
The bot's jobs require `tickr-secrets.service`: it fails, and they do not start, while none of
`tickr-bot/env`, `tickr-bot/apns` and `tickr-bot/massive` has a value.

### Apple push key

The `.p8` key goes in `TICKR_APNS_KEY` as base64 on one line (`config/bot.toml` of tickr-bot names
the three variables). `jq` builds the JSON on stdin, so the key never lands in a file, an
argument or the shell history:

```sh
K=~/.config/tickr/apns/AuthKey_<key id>.p8
base64 -i "$K" | tr -d '\n' \
  | jq -Rc --arg id '<key id>' --arg team '<team id>' \
      '{TICKR_APNS_KEY_ID: $id, TICKR_APNS_TEAM_ID: $team, TICKR_APNS_KEY: .}' \
  | aws secretsmanager put-secret-value --secret-id tickr-bot/apns --secret-string file:///dev/stdin \
      --query VersionId --output text
```

Then load it as above (`sudo systemctl restart tickr-secrets`).

### Massive key

`MASSIVE_API_KEY` goes from the Mac's `~/.config/tickr/env` to `tickr-bot/massive`; Python reads
the one line and writes the JSON to the CLI's stdin, so the value never lands in an argument, a
file or the shell history, and the Mac never reads the secret back:

```sh
python3 -I -c 'import json,os,re,sys
t=open(os.path.expanduser("~/.config/tickr/env")).read()
m=re.search(r"^(?:export )?MASSIVE_API_KEY=([\x27\x22]?)(.+?)\1$",t,re.M)
sys.exit("MASSIVE_API_KEY not in ~/.config/tickr/env") if not m else print(json.dumps({"MASSIVE_API_KEY":m.group(2)}))' \
  | aws secretsmanager put-secret-value --secret-id tickr-bot/massive --secret-string file:///dev/stdin \
      --query VersionId --output text
```

Order: `terraform apply` first (it creates the secret and lets the server role read it), then the
write. Right after the write, run `sudo systemctl restart tickr-secrets` and read its line. If it
says `MASSIVE_API_KEY: different values in tickr-bot/env and tickr-bot/massive`, the old env
file still serves the running server, but `/run` is memory: a reboot would leave no env file and
the bot would not start. Before any reboot, write `tickr-bot/env` whole again from the Mac file
(above), so both hold the same key.

## A server for another user

Each user's bot has a server of its own from this same stack, in a Terraform workspace of its own:
`default` is the first server, any other workspace a further one. The workspace's name ends the name
of everything that server owns (`tickr-bot-second/env`, alarm `tickr-bot-second-heartbeat`, metric
namespace `Tickr/Bot-second`), and its state is a file of its own, so an apply for one server cannot
touch another. A further server uses the first one's image registry and nightly snapshot rule, and
has no tickr-auth: accounts stay on the first server. None of tickr-auth's units is installed there,
and `/auth/v1` on its name answers 502.

A further server may pull release images but not mark them. `tickr-image-pull` there takes only a
commit that already has its `release-<commit>` tag, so every release goes to the first server first.

**It starts a second paid server**: about $30 a month with t3.small, its address, disks, secrets,
alarms and snapshots. Only after the owner's yes on that sum.

```sh
export AWS_PROFILE=tickr
cd ~/Development/tickr-infra/ops/aws/bot
terraform init
terraform workspace new second        # once; afterwards: terraform workspace select second
terraform apply -var alert_email='you@example.com' -var bot_domain='<its own name>' -var expose_api=true
terraform workspace select default    # the first server again
```

The plan must show only things to add. `bot_domain` is refused while it is the first server's name.
Then, as for the first server: confirm the alarm e-mail, point the name's A record at
`server_address`, and fill the secrets under this server's names (`terraform output massive_secret`,
`apns_secret`, `offsite_telegram_secret`). `bot_secret` stays empty: the user's broker key is entered
on the site, never here, and their alerts go by push. Push is that server's main alert channel
(`[alerts] main_channel = "push"` in tickr-bot `config/servers/<name>.toml`), so preflight asks for
the Apple push key and a signed-in phone there, not for Telegram. `offsite_telegram_secret` gets the
operator's own two Telegram values, the first server's: a silent server is the operator's to repair.

Before the first server's next apply, check that `terraform workspace show` says `default` and that
the plan changes nothing by itself: the resources only it owns show as moved to an index (`[0]`,
`moved.tf`), never as destroyed or replaced.

## Shared market feed (first server only)

One Massive connection for several bots while they trade on paper (tickr-bot `docs/feed-share.md`).
A temporary piece: the first-boot script does not install it, and Terraform only holds its uid and
port (`feed_uid`, `feed_port`) and creates nothing for it. It costs nothing more a month: it runs on the first server and
keeps its secrets in `tickr-bot/massive`.

| Part | What it is |
|---|---|
| Account `tickr-feed` (uid `feed_uid`, no other service's) | Runs the container and owns its env file. Not in the docker group, no home, no shell |
| Metadata refusal for its uid | Keeps it from the server role, as for the other accounts: set at once and at every boot by `tickr-imds-block.service`, from `/srv/tickr/etc/feed.env` |
| The container's own bridge network (tickr-bot `ops/feedshare/compose.yaml`) | A second fence: it reaches neither the server's loopback ports nor, with the metadata hop limit of 1, the server role. Its port is published on `127.0.0.1` only. Start the feed only from a release whose compose file has it |
| `TICKR_FEED_*` names in `tickr-bot/massive` | Massive's own key (`TICKR_FEED_MASSIVE_KEY`) and each bot's token (`TICKR_FEED_TOKEN_FIRST`, …). `tickr-secrets feed` writes only these into `/run/tickr-feed/env` (600, `tickr-feed`), and no other service's file ever gets them |
| `/etc/caddy/sites/feed.caddy` | The feed's public name, open only to the listed servers' addresses; any other caller's connection is closed. Each bot needs its token as well |

Install, after the owner's yes and with the bot flat, with `IID` and `send()` from "Install on the
running server" in the tickr-auth section. First the A record of `feed.tickr.bot`, pointing at
`server_address`; then `files/Caddyfile` (below), and:

```sh
send tickr-secrets /usr/local/bin/tickr-secrets 755
send tickr-imds-block.service /etc/systemd/system/tickr-imds-block.service 644
send ../feed/tickr-feed-setup /usr/local/bin/tickr-feed-setup 755
send ../feed/tickr-feed-secrets.service /etc/systemd/system/tickr-feed-secrets.service 644
send ../feed/docker-tickr-feed.conf /etc/systemd/system/docker.service.d/tickr-feed.conf 644
```

Then in an SSM session, with this server's address and that of every further server whose bot uses
the feed (rerun it with the longer list when one is added). The first two values are
`terraform output feed_uid` and `terraform output feed_port`:

```sh
sudo tickr-feed-setup <feed_uid> <feed_port> feed.tickr.bot <first server's address> <second server's address>
```

It checks the Caddy configuration before reloading it and keeps nothing of a refused one. The owner
then writes `tickr-bot/massive` whole again with the feed's names in it, and `sudo systemctl restart
tickr-feed-secrets` writes the env file. Starting the feed and pointing the bots at it: tickr-bot
`docs/feed-share.md`. Undo: stop the container, then `sudo tickr-feed-setup
--remove`, which deletes the site, the account and its metadata rule, both units, the env file and
`/srv/tickr/feed`. By hand after it: the script itself (`/usr/local/bin/tickr-feed-setup`), the
`TICKR_FEED_*` names in `tickr-bot/massive` and the A record.

## Changes on a running server

Terraform ignores a new Ubuntu image and changes to `user-data.sh` on the existing server, so an
apply never stops or replaces it. A change to the first-boot script is run once through SSM
while the bot is flat, or the server is rebuilt on a weekend while flat: turn off termination
protection, `terraform apply -replace=aws_instance.bot`; the data disk and address stay. After a
rebuild, check in an SSM session that `cloud-init status --long` says `done` (the script is
passed gzipped since tickr-infra #7) and rerun the metadata-block checks below.

### Metadata block on the server already running (once, while flat)

The hop limit changes in place with `terraform apply`. The uid rule (`files/tickr-imds-block.service`)
arrived after the first boot, so install it once through SSM:
```sh
cd ~/Development/tickr-infra/ops/aws/bot && export AWS_PROFILE=tickr
IID=$(terraform output -raw instance_id)
UID_=$(terraform output -raw service_uid)
B=$(base64 < files/tickr-imds-block.service | tr -d '\n')
ID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
  --parameters "commands=[\"echo $B | base64 -d > /etc/systemd/system/tickr-imds-block.service\",\"echo TICKR_SERVICE_UID=$UID_ > /srv/tickr/etc/uid.env\",\"systemctl daemon-reload\",\"systemctl enable --now tickr-imds-block.service\",\"iptables -S OUTPUT | grep 169.254.169.254\",\"sudo -u tickr curl -s -m 3 http://169.254.169.254/ || echo blocked-for-tickr\"]" \
  --query Command.CommandId --output text)
sleep 10; aws ssm get-command-invocation --command-id "$ID" --instance-id "$IID" --query '[Status,StandardOutputContent]' --output text
```
The output must show the REJECT rule and `blocked-for-tickr`. The rule fails open (no rule if the
unit or `uid.env` is missing, and nothing alerts), so run the same two checks again after every
rebuild of the server:
```sh
ID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
  --parameters 'commands=["iptables -S OUTPUT | grep 169.254.169.254","sudo -u tickr curl -s -m 3 http://169.254.169.254/ || echo blocked-for-tickr"]' \
  --query Command.CommandId --output text)
sleep 10; aws ssm get-command-invocation --command-id "$ID" --instance-id "$IID" --query '[Status,StandardOutputContent]' --output text
```

### Env files before Docker at boot (once, on the server already running)

`files/docker-tickr.conf` orders Docker after `tickr-secrets.service`,
`tickr-auth-secrets.service` and `tickr-keys-secrets.service` (installed in "Broker keys worker"
below; until then the order just names it), and each gives up after 120 s. Install the three files
with `IID` and `send()` from "Install on the running server" in the tickr-auth section (each file
checked by sha256 and moved
into place whole), then reload systemd; nothing restarts, and the order takes effect at the next
boot:
```sh
send tickr-secrets.service /etc/systemd/system/tickr-secrets.service 644
send tickr-auth-secrets.service /etc/systemd/system/tickr-auth-secrets.service 644
send docker-tickr.conf /etc/systemd/system/docker.service.d/tickr.conf 644
ID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
  --parameters 'commands=["set -e","systemctl daemon-reload","systemctl show docker.service -p After --value | grep -o secrets.service | wc -l","systemctl show tickr-secrets.service tickr-auth-secrets.service -p TimeoutStartUSec --value"]' \
  --query Command.CommandId --output text)
sleep 10; aws ssm get-command-invocation --command-id "$ID" --instance-id "$IID" --query '[Status,StandardOutputContent]' --output text
```
The output must show three `installed` lines, then `3` and `2min` twice. After the next reboot
`/run/tickr/env` must be a regular file (`stat -c %F`) and the chart feed and watchdog containers
must be running.

### Grow the data disk (online)

Raise `data_disk_gb`, apply (the disk grows in place, the server keeps running), then in an SSM
session `sudo resize2fs "$(findmnt -n -o SOURCE /srv/tickr/data)"`.

### Smaller data disk (once, 2026-11-27)

EBS cannot shrink a disk. `move-data-disk.sh` snapshots the old disk, copies the folder to a new
one with Docker stopped (a few minutes), compares checksums of every file, and puts the new disk
where the old one was; it never deletes anything. Then Terraform is pointed at the new disk;
`prevent_destroy` stays on.

When: only the API and the watchdog may run (the script refuses otherwise, before it creates
anything; it starts the watchdog again after the copy), so after 20:00 ET or at the weekend;
not at 19:00 ET on a weekday (`tickr-nightly-fetch`) and not at `snapshot_time_utc`. The API is
down during the copy, so `tickr-bot-heartbeat` mails "down" and then "OK".

Run it before the first apply with `data_disk_gb` = 30: until then a plan would try to shrink the
old disk, which AWS refuses. No `apply` between `state rm` and the second `import`: in that gap
Terraform does not know the disk and would plan a new empty one at `/dev/sdf`.
```sh
cd ~/Development/tickr-infra/ops/aws/bot && export AWS_PROFILE=tickr
sh move-data-disk.sh 30
terraform state pull > ~/state-before-move.json
terraform state rm aws_volume_attachment.data aws_ebs_volume.data
terraform import aws_ebs_volume.data <new disk id, printed by the script>
terraform import aws_volume_attachment.data /dev/sdf:<new disk id>:<instance id>
terraform plan -var alert_email=...
```
The plan must show exactly: `aws_instance.bot` updated in place (`instance_type`, when t3.small
is applied with it; the apply stops and starts the server), `aws_volume_attachment.data` updated
in place (`stop_instance_before_detaching`), `aws_ebs_volume.data` unchanged, nothing created,
destroyed or replaced, and under "Changes to Outputs" the new `data_volume_id`. Stop on anything else (`~/state-before-move.json` is the state before).
Delete the old disk (`aws ec2 delete-volume`) after the bot has run on the new one for a few days;
keep the snapshot until then too.

#### If the move stops

The script prints what it left behind and the disks' attachments. Do not run it again first:
each run makes a new snapshot and a new disk.
- It stopped before "copied" (the server step restores itself): the bot is on the old disk. Delete
  the new disk once it is detached (`aws ec2 detach-volume --volume-id NEW`, then
  `aws ec2 delete-volume --volume-id NEW`) and the snapshot (`aws ec2 delete-snapshot
  --snapshot-id SNAP`), then find the cause before a new run.
- It stopped after "copied": `/etc/fstab` names the new disk. Finish forward or go back as the
  script's header says; delete nothing until the bot runs again.

## Runtime on the server (first boot)

`user-data.sh` also installs the files in `files/`:

- `tickr-secrets` and `tickr-secrets.service`: at every boot, before Docker (`docker-tickr.conf`,
  ordering only) and the bot's jobs (their units carry `Requires=`/`After=tickr-secrets.service`), the secret is written to `/run/tickr/env`,
  mode 600, owner `tickr`, in the `NAME='value'` form the container entrypoint sources. `/run`
  is memory: the file never reaches the disk or its snapshots. The script refuses, writing
  nothing, a secret that is not a JSON object of names to non-empty strings, or a value holding
  `'` or a newline. It never prints a value.
- Caddy (`Caddyfile`, drop-in `caddy-tickr.conf`): HTTPS for `bot_domain` in front of the API's
  remote port, certificate from Let's Encrypt through the TLS-ALPN challenge on 443. Caddy
  forwards the original Host, so the API's `remote_hosts_file` (in the data folder) must list
  the domain, as it lists the Tailscale name on the Mac. Installed but off, with port 443 closed,
  until the API is exposed (below).
- `tickr-heartbeat` with a 10-second timer (`heartbeat_seconds`): one high-resolution CloudWatch
  point (`Tickr/Bot` `Heartbeat`) while the server and its local API answer, and the copy of the
  off-server alarm's file (below). Alarm `tickr-bot-heartbeat` fires after
  `heartbeat_missing_seconds` without a single point.

Caddy and the heartbeat read `/srv/tickr/etc/ports.env` (`TICKR_API_PORT`,
`TICKR_API_REMOTE_PORT`), which `render-systemd` writes from `config/bot.toml` on the first
deploy, so the ports have one source. Until then both fail and the heartbeat alarm is on.

## Off-server alarm

Nothing on a server that is down can tell anyone, so when `tickr-bot-heartbeat` fires, AWS does:
it mails the owner (SNS), and the function `tickr-bot-offsite-alarm` (`offsite.tf`,
`offsite/index.mjs`) sends a Telegram message, an alert push to every device and, while a Live
Activity is live, its red "Bot silent" alarm. What it sends is the bot watchdog's file
(tickr-bot `[offsite_alarm]`, `runtime/offsite.py`): the texts, one ready push per device
token (`pushes`) and, while the card listens on broadcast channels, the card's alarm once per
channel (`channel_pushes`, sent to `/4/broadcasts/apps/<bundle>` with `apns-channel-id`; the log
shows it as `channel liveactivity <status>`, never the channel id), no credential. `tickr-heartbeat` copies it to the bucket `tickr-bot-offsite-<account>`
when it changed, with curl signing the request (the AWS CLI is too heavy every 10 seconds; the
role's credentials reach curl on stdin, never on its command line). The function reads
`tickr-bot/apns` and its own `tickr-bot/offsite-telegram`, never `tickr-bot/env`. It sends no
push from a file whose `written_at` is more than `offsite_max_age_seconds` old (the watchdog
stopped before the server, so its tokens and channels may be stale; Telegram still goes out) and
skips a token past its `expires_at` (a channel push has none). When the server
answers again, the bot's next Live Activity push puts the card back by itself.

Cost: about $0.30 a month for the high-resolution alarm, $0.40 for the Telegram secret, about
$0.22 for the bucket's writes (at most one a minute); the rest is inside the free tier.

Rollout on the server already running, in this order, so the 60-second alarm never watches the
old one-point-a-minute heartbeat:

1. Before the apply, install the new `tickr-heartbeat`, `tickr-heartbeat.service` and
   `tickr-heartbeat.timer` through SSM, then `systemctl daemon-reload && systemctl restart
   tickr-heartbeat.timer`. With no `offsite.env` yet it sends only the metric, which the current
   role already allows.
2. Apply.
3. Fill the Telegram secret from the Mac with the same two values as in the first server's
   `tickr-bot/env` (`TICKR_TELEGRAM_BOT_TOKEN`, `TICKR_TELEGRAM_CHAT_ID`), the same way as the other secrets
   (never on a command line that is logged).
4. Write `/srv/tickr/etc/offsite.env` (`TICKR_OFFSITE_BUCKET`, `TICKR_OFFSITE_FILE`,
   `TICKR_OFFSITE_MAX_BYTES`, as `user-data.sh` does) through SSM; the next point copies the file.

The heartbeat reads the file as the `tickr` account (a link in the data folder reaches nothing
root-only) and refuses one over `offsite_max_bytes`.

Test: `aws cloudwatch set-alarm-state --alarm-name tickr-bot-heartbeat --state-value ALARM
--state-reason test` sends everything once (the next points put the alarm back to OK); the
function's log `/aws/lambda/tickr-bot-offsite-alarm` shows one line of counts and statuses.

## Expose the API

Off by default: with port 443 open, a device token is the only barrier in front of operator
commands, where on the Mac the tailnet stands in front of it too. Turn it on only when the API
refuses repeated bad tokens per address (it does: `[api] remote_auth_*`, docs/api.md "Failed
authentication limit", keyed on the last `X-Forwarded-For` entry Caddy sets), its error paths
leak nothing, and the owner has decided which commands may be reached from the internet. Then:

1. `terraform apply -var expose_api=true ...` opens 443.
2. In an SSM session on the server: `sudo systemctl enable --now caddy`.
3. Add the `bot_domain` A record at the registrar, pointing at `server_address`.

### tickr-secrets on the running server

A change to `files/tickr-secrets` reaches the running server through SSM. Apply Terraform first:
the server role must be allowed to read every secret the script reads, or it refuses and the
bot's jobs do not start. The copy is checked against the sha256 of the Mac's file before it
replaces the running one. The new file takes effect at the next
`systemctl restart tickr-secrets` (run it while flat: the bot's jobs restart with it):
```sh
cd ~/Development/tickr-infra/ops/aws/bot && export AWS_PROFILE=tickr
IID=$(terraform output -raw instance_id)
B=$(base64 < files/tickr-secrets | tr -d '\n')
H=$(shasum -a 256 files/tickr-secrets | cut -d' ' -f1)
ID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
  --parameters "commands=[\"set -e\",\"echo $B | base64 -d > /usr/local/bin/tickr-secrets.new\",\"echo '$H  /usr/local/bin/tickr-secrets.new' | sha256sum -c\",\"chmod 755 /usr/local/bin/tickr-secrets.new\",\"mv /usr/local/bin/tickr-secrets.new /usr/local/bin/tickr-secrets\",\"echo installed\"]" \
  --query Command.CommandId --output text)
sleep 10; aws ssm get-command-invocation --command-id "$ID" --instance-id "$IID" --query '[Status,StandardOutputContent]' --output text
```
The output must end with `installed`.

### Caddyfile on the running server

A change to `files/Caddyfile` reaches the running server through SSM; a reload keeps
connections and does not touch the bot:
```sh
cd ~/Development/tickr-infra/ops/aws/bot && export AWS_PROFILE=tickr
IID=$(terraform output -raw instance_id)
B=$(base64 < files/Caddyfile | tr -d '\n')
ID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
  --parameters "commands=[\"set -e\",\"echo $B | base64 -d > /etc/caddy/Caddyfile.new\",\"set -a; . /srv/tickr/etc/domain.env; . /srv/tickr/etc/ports.env; set +a; caddy validate --config /etc/caddy/Caddyfile.new --adapter caddyfile\",\"mv /etc/caddy/Caddyfile.new /etc/caddy/Caddyfile\",\"systemctl reload caddy\",\"systemctl is-active caddy\"]" \
  --query Command.CommandId --output text)
sleep 10; aws ssm get-command-invocation --command-id "$ID" --instance-id "$IID" --query '[Status,StandardOutputContent]' --output text
```
`caddy validate` refuses a broken file before it replaces the running one.

## tickr-auth

The account service (tickr-bot `docs/auth.md`, image `tickr-bot:auth-<commit>`, compose project
`ops/auth/compose.yaml`) on the same server, fenced off from the bot:

| Piece | What it does |
|---|---|
| Account `tickr-auth` (`auth_uid`, never `service_uid`) | Runs the container. Not in the docker group, no home, no shell. CI checks the uid against tickr-bot's `TICKR_AUTH_UID` and that it differs from the bot's. |
| `aws_secretsmanager_secret.auth_env` (`tickr-auth/env`) | Its credential variables (`TICKR_AUTH_GRANT_KEY`, `TICKR_AUTH_DATA_KEY`, `TICKR_AUTH_REVOKE_TOKEN`), same read policy as `tickr-bot/env`. The server role reads both secrets, so the separation on the server is the host account and the file mode, not IAM. `tickr-auth-secrets.service` (`tickr-secrets auth`) writes them to `/run/tickr-auth/env`, 600, owner `tickr-auth`: the bot's account never holds them and tickr-auth never holds the bot's. |
| `aws_ebs_volume.auth` (1 GiB gp3, encrypted, `prevent_destroy`) at `/srv/tickr/auth/data` | Its SQLite store ([store] `store_dir`), 0700 `tickr-auth`, on a disk of its own: never mounted into the bot's containers, and a restore of one service never rolls back the other. Snapshotted nightly with the data disk (same tag and policy). |
| `/srv/tickr/auth/sync` (2750: setgid, owner `tickr-auth`, group = the bot account's group) | Folder of the snapshot socket tickr-auth serves the trading API (tickr-bot `[sync]` and `[api] auth_sync_*`): only tickr-auth can create or replace a file there; setgid gives the socket (0660) the bot's group, so the API's uid connects through its own primary group (no supplementary groups; tickr-auth refuses to serve a socket of another group); mounted read-write into tickr-auth's container and read-only into the API's. Both ends also check each other's uid (`SO_PEERCRED`). Made by `tickr-auth-setup`; unused while both switches are off. |
| `tickr-auth-firewall` (+ `.service`) | One iptables/ip6tables chain for its uid, applied atomically at every boot after `tickr-imds-block`: it may answer on `auth_port` (packets from that port that open no connection) and connect to `127.0.0.1:auth_revoke_port` (the trading API's revoke route) and to its mail relay on `127.0.0.1:8772`, nothing else: no other loopback port, no instance metadata, no other internet address. The relay limits the host, not what is sent there: SES serves every AWS account at that name and the TLS is tickr-auth's own, so a taken-over tickr-auth could mail out what it holds with another account's keys (as it could already hand it out in its answers on `auth_port`). The chain keeps it from the server's other services and the server role; it does not keep its own data in. Only refusing rules may precede its jump in OUTPUT; the apply moves a misplaced jump first. Metadata is also refused to the uid by `tickr-imds-block`, which Docker requires, so the server role stays out of reach when this chain fails. |
| `docker-tickr.conf` (drop-in for docker.service) | Docker requires `tickr-imds-block` (no container starts without it) and waits for `tickr-auth-firewall` without requiring it: a failed or restarted auth firewall never stops Docker or the bot. Its failure starts `tickr-auth-guard.service` (`OnFailure=`), which stops tickr-auth's containers only. Docker also waits, without requiring them, for `tickr-secrets.service`, `tickr-auth-secrets.service` and `tickr-keys-secrets.service` (each gives up after 120 s), so the env files exist before Docker restarts the containers that bind them. |
| `tickr-auth-guard.timer` | Every minute `tickr-auth-firewall --guard` compares the rules with what they must be (chain exact, jump first in OUTPUT) and stops tickr-auth's containers if they differ or its settings in `auth.env` are not numbers, so a flush or reload while it runs stops it within a minute. The start below runs the same check first. |
| `tickr-auth-mail.socket`, `.service` | Its way to SES, whose addresses change, so no firewall rule can name them. The relay (`systemd-socket-proxyd`, started by a connection) leads to `email.<region>.amazonaws.com:443` only and sees only TLS. In the container that name is `127.0.0.2` (tickr-bot `ops/auth/compose.yaml`); a nat rule brings port 443 of it to the relay's port. |
| IAM user `tickr-auth-mail` (`mail.tf`) | May send mail from `auth_mail_from` only, and only from this server's address. tickr-auth is kept from the server role, so it has a key of its own. |
| `aws_secretsmanager_secret.auth_mail` (`tickr-auth/mail`) | That key, merged into `/run/tickr-auth/env` once filled. About 0.40 USD a month. |
| Alarm `tickr-bot-auth-guard` | Each time the guard stops tickr-auth it sends one point of `Tickr/Bot AuthGuardStopped`; any point mails the owner through `tickr-bot-alarms`, and the alarm mails OK a minute after the rules are back. About 0.10 USD a month (one alarm; the metric costs nothing in months without a point). |
| uid numbers | `tickr-imds-block`, `tickr-auth-firewall` and `tickr-keys-firewall` take a uid only as a number without a leading zero: iptables would also take a name or a range (`0-4294967294` would refuse metadata to root's units too), and 0 is root. A bad value in `uid.env`, `auth.env` or `keys.env` fails `tickr-imds-block`, which Docker requires, so neither Docker nor the bot starts until it is corrected. |
| Caddy route `/auth/v1/*` | To `127.0.0.1:auth_port` with the path and Host unchanged, `X-Forwarded-For` set to the TCP client, no `Cookie` passed in and no `Set-Cookie` out. Everything else still goes to the trading API; its revoke route has its own loopback port, which Caddy never forwards to. |
| `tickr-image-pull auth <commit>` | Pulls `auth-<commit>` and marks it `release-auth-<commit>`, kept like the bot's releases. |

The snapshots are crash-consistent, which is enough for this store: SQLite in WAL mode with
`synchronous = FULL` keeps every committed transaction across a power cut, and the store is one
file on one disk. Restore check (once after the first night, then after any change to the store's
format): create a volume from the newest `tickr-auth-data` snapshot in the server's zone, attach
it to the server, mount it read-only on `/mnt/auth-restore`, run
`python3 -c "import sqlite3; print(sqlite3.connect('file:/mnt/auth-restore/auth.sqlite3?mode=ro', uri=True).execute('PRAGMA integrity_check').fetchone())"`,
expect `('ok',)`, unmount, detach and delete that volume (cents, minutes).

Monthly cost: the secret 0.40 USD, the disk 0.08 USD, its snapshots under 0.01 USD (a store of a
few MB), the extra images in the registry under 0.05 USD, the guard's alarm 0.10 USD, the
mail secret 0.40 USD: about 1.05 USD in all, and SES's 0.10 USD per thousand mails. The service
itself runs on the existing server within the limits in its compose file.

### Install on the running server (once, while flat, after the apply)

The apply creates the secret, the disk and its attachment and lets the server role read the
secret; it never touches the running server. Then the host files go over through SSM, each
checked against the Mac's sha256, and `tickr-auth-setup` prepares the host (it never starts
tickr-auth, never touches the bot's containers and does not restart Docker; the drop-in takes
effect at the next boot):
```sh
cd ~/Development/tickr-infra/ops/aws/bot && export AWS_PROFILE=tickr
IID=$(terraform output -raw instance_id)
send() {  # $1 file in files/, $2 path on the server, $3 mode
  B=$(base64 < "files/$1" | tr -d '\n'); H=$(shasum -a 256 "files/$1" | cut -d' ' -f1)
  ID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
    --parameters "commands=[\"set -e\",\"install -d $(dirname "$2")\",\"echo $B | base64 -d > $2.new\",\"echo '$H  $2.new' | sha256sum -c\",\"chmod $3 $2.new\",\"mv $2.new $2\",\"echo installed $2\"]" \
    --query Command.CommandId --output text)
  sleep 5; aws ssm get-command-invocation --command-id "$ID" --instance-id "$IID" --query '[Status,StandardOutputContent]' --output text
}
send tickr-secrets /usr/local/bin/tickr-secrets 755
send tickr-image-pull /usr/local/bin/tickr-image-pull 755
send tickr-imds-block.service /etc/systemd/system/tickr-imds-block.service 644
send tickr-auth-setup /usr/local/bin/tickr-auth-setup 755
send tickr-auth-firewall /usr/local/bin/tickr-auth-firewall 755
send tickr-auth-firewall.service /etc/systemd/system/tickr-auth-firewall.service 644
send tickr-auth-secrets.service /etc/systemd/system/tickr-auth-secrets.service 644
send tickr-auth-guard.service /etc/systemd/system/tickr-auth-guard.service 644
send tickr-auth-guard.timer /etc/systemd/system/tickr-auth-guard.timer 644
send tickr-auth-mail.socket /etc/systemd/system/tickr-auth-mail.socket 644
send tickr-auth-mail.service /etc/systemd/system/tickr-auth-mail.service 644
send docker-tickr.conf /etc/systemd/system/docker.service.d/tickr.conf 644
ARGS="$(terraform output -raw auth_uid) $(terraform output -raw auth_port) $(terraform output -raw auth_revoke_port) $(terraform output -raw auth_volume_id)"
ID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
  --parameters "commands=[\"/usr/local/bin/tickr-auth-setup $ARGS\",\"iptables -S TICKR-AUTH-OUT\",\"sudo -u tickr-auth curl -s -m 3 http://169.254.169.254/ || echo metadata-blocked\",\"set -a; . /srv/tickr/etc/ports.env; set +a; sudo -u tickr-auth curl -s -m 3 http://127.0.0.1:\$TICKR_API_PORT/ || echo api-blocked\",\"set -a; . /srv/tickr/etc/ports.env; . /srv/tickr/etc/auth.env; set +a; sudo -u tickr-auth python3 -I -c 'import socket,sys; s=socket.socket(); s.settimeout(3); s.bind((\\\"127.0.0.2\\\", int(sys.argv[1]))); s.connect((\\\"127.0.0.1\\\", int(sys.argv[2])))' \$TICKR_AUTH_PORT \$TICKR_API_PORT 2>/dev/null || echo api-blocked-from-auth-port\"]" \
  --query Command.CommandId --output text)
sleep 15; aws ssm get-command-invocation --command-id "$ID" --instance-id "$IID" --query '[Status,StandardOutputContent]' --output text
```
The output must end with `tickr-auth-setup: done`, show the chain's four rules, and print
`metadata-blocked`, `api-blocked` and `api-blocked-from-auth-port` (a connection from the
service's own port on another loopback address, which `curl` cannot try). Then Caddy, whose drop-in now reads `auth.env`: send
`caddy-tickr.conf` to `/etc/systemd/system/caddy.service.d/tickr.conf`, then the Caddyfile as in
"Caddyfile on the running server", with `. /srv/tickr/etc/auth.env;` added to its validate
command and `systemctl daemon-reload; systemctl restart caddy` in place of the reload (a new
environment file needs a restart: a second without HTTPS). Until tickr-auth runs, `/auth/v1`
answers 502 and nothing else changes.

### Guard alert and uid checks on a server installed before them

`terraform apply` adds the alarm `tickr-bot-auth-guard` (nothing on the server changes). Then,
with `send()` from the install above, the three changed files, and one check run of the guard:
```sh
send tickr-imds-block.service /etc/systemd/system/tickr-imds-block.service 644
send tickr-auth-firewall /usr/local/bin/tickr-auth-firewall 755
send tickr-auth-guard.service /etc/systemd/system/tickr-auth-guard.service 644
ID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
  --parameters 'commands=["systemctl daemon-reload","tickr-auth-firewall --check","systemctl start tickr-auth-guard.service && echo guard-ok"]' \
  --query Command.CommandId --output text)
sleep 10; aws ssm get-command-invocation --command-id "$ID" --instance-id "$IID" --query '[Status,StandardOutputContent]' --output text
```
The output must show `rules for uid … in place` and `guard-ok`. `tickr-imds-block` keeps its
rules from boot; the new unit file takes effect at the next boot.

### tickr-auth's mail on a server installed before it

`terraform apply` adds the mail user, its policy and the secret `tickr-auth/mail` (0.40 USD a
month); nothing on the server changes. Then make the user's key,
straight into the secret (nothing is printed or written to a file):
```sh
cd ~/Development/tickr-infra/ops/aws/bot && export AWS_PROFILE=tickr AWS_REGION=us-east-1
aws iam create-access-key --user-name tickr-auth-mail --output json | python3 -c '
import json, sys
key = json.load(sys.stdin)["AccessKey"]
print(json.dumps({"TICKR_AUTH_SES_KEY_ID": key["AccessKeyId"],
                  "TICKR_AUTH_SES_SECRET": key["SecretAccessKey"]}))' \
  | aws secretsmanager put-secret-value --secret-id tickr-auth/mail --secret-string file:///dev/stdin --query Name
```
With `send()` from the install above, the changed files. The guard's timer rests while the rules
change, or it would stop tickr-auth for rules it does not know yet:
```sh
send tickr-secrets /usr/local/bin/tickr-secrets 755
send tickr-auth-mail.socket /etc/systemd/system/tickr-auth-mail.socket 644
send tickr-auth-mail.service /etc/systemd/system/tickr-auth-mail.service 644
ID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
  --parameters 'commands=["systemctl stop tickr-auth-guard.timer"]' --query Command.CommandId --output text); sleep 5
send tickr-auth-firewall /usr/local/bin/tickr-auth-firewall 755
send tickr-auth-setup /usr/local/bin/tickr-auth-setup 755
ID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
  --parameters 'commands=["systemctl daemon-reload","tickr-auth-firewall","tickr-auth-firewall --check","systemctl start tickr-auth-guard.timer","systemctl enable --now tickr-auth-mail.socket","systemctl restart tickr-auth-secrets && echo secrets-ok","sudo -u tickr-auth curl -s -m 10 -o /dev/null -w \"ses %{http_code}\\n\" --resolve email.us-east-1.amazonaws.com:443:127.0.0.2 https://email.us-east-1.amazonaws.com/","sudo -u tickr-auth curl -s -m 3 https://1.1.1.1/ || echo internet-blocked"]' \
  --query Command.CommandId --output text)
sleep 20; aws ssm get-command-invocation --command-id "$ID" --instance-id "$IID" --query '[Status,StandardOutputContent]' --output text
```
The output must show the rules in place, `secrets-ok`, `ses` with an HTTP status other than `000`
(TLS with SES through the relay) and `internet-blocked`. If a step fails, start
`tickr-auth-guard.timer` again. tickr-auth reads the new variables when its container is created
anew, and sends mail only once tickr-bot's `config/auth.toml` `[email] enabled` is on.

To replace the user's key: run the command above again (the secret holds nothing else, and a user may
have two keys), restart `tickr-auth-secrets`, recreate the container, check one mail, then
`aws iam delete-access-key` the old one.

### Start tickr-auth (after the owner's yes on its rollout)

Fill `tickr-auth/env` from a file that never enters the repo, as for the bot (tickr-bot
`docs/auth.md` names each variable and how to make it), then in an SSM session, with the full
commit of main whose image CI pushed:
```sh
C=<40-character commit>
sudo tickr-auth-firewall --check
sudo systemctl restart tickr-auth-secrets
sudo tickr-image-pull auth "$C"
. /srv/tickr/etc/registry.env
IMAGE="$TICKR_IMAGE_REPOSITORY:auth-$C"
sudo docker run --rm --entrypoint cat "$IMAGE" /app/config/auth.toml | sudo tee /srv/tickr/auth/etc/auth.toml >/dev/null
curl -fsSL "https://raw.githubusercontent.com/tickr-devs/tickr-bot/$C/ops/auth/compose.yaml" | sudo tee /srv/tickr/auth/etc/compose.yaml >/dev/null
# Every switch of the config must still be off at the first start; this refuses otherwise.
python3 -I -c 'import sys, tomllib
raw = tomllib.load(open(sys.argv[1], "rb"))
on = [f"[{s}] {k}" for s, v in raw.items() if isinstance(v, dict) for k, x in v.items() if x is True]
print("switches on:", on or "none")
sys.exit(1 if on else 0)' /srv/tickr/auth/etc/auth.toml
sudo env TICKR_AUTH_IMAGE="$IMAGE" TICKR_AUTH_UID="$(id -u tickr-auth)" \
  TICKR_AUTH_CONFIG_HOST=/srv/tickr/auth/etc/auth.toml TICKR_AUTH_ENV_HOST=/run/tickr-auth/env \
  TICKR_AUTH_DATA_HOST=/srv/tickr/auth/data TICKR_AUTH_SYNC_HOST=/srv/tickr/auth/sync \
  docker compose -f /srv/tickr/auth/etc/compose.yaml up -d
```
The env file holds only the names of `tickr-auth/env` and `tickr-auth/mail` (`tickr-secrets auth`
reads no other secret).
Switching a feature on is a reviewed change of `auth.toml` in tickr-bot and a new image, never an
edit on the server. `docker compose -p tickr-auth stop` stops it; the bot, its API and position protection never
depend on it.

## Broker keys worker

The process that takes in a broker key entered on tickr.bot and hands it to the bot (tickr-bot
`docs/broker-keys.md`, `ops/keys/compose.yaml`). Not started by anything here, and the bot does not
need it while its key is in `tickr-bot/env`. Every server is to take its key this way; the first one's
moves out of `tickr-bot/env` once (tickr-bot `docs/broker-keys.md`, "Moving a key out of the env
file").

| Part | What it is |
|---|---|
| Account `tickr-keys` (`keys_uid`, never `service_uid` or `auth_uid`) | Runs the container, from the bot's own image. Not in the docker group, no home, no shell, refused the instance metadata by `tickr-imds-block` |
| `tickr-keys-firewall` (+ `.service`) | The container uses host networking, so this chain for its uid is its fence: DNS to the host's own resolver (`127.0.0.53`, its one loopback address) and HTTPS to other machines, nothing else (no other loopback port, no metadata, no IPv6). It does not limit which HTTPS host: the broker's addresses change. Applied at boot after `tickr-auth-firewall`, whose jump must stay first in OUTPUT, and before `tickr-keys-secrets.service`, which requires it: a fence that fails at boot leaves no env file and the worker does not start |
| `tickr-keys-guard.timer` | Every minute `tickr-keys-firewall --guard` compares the rules with what they must be and stops the worker's containers if they differ, so rules lost while it runs stop it within a minute. No alarm of its own: the bot trades on without the worker, and rules lost by a flush stop tickr-auth too, whose alarm mails the owner |
| `aws_secretsmanager_secret.keys_env` (`tickr-keys/env`) | Its three secrets (`TICKR_KEYS_PRIVATE_KEY`, `TICKR_KEYS_DATA_KEY`, `TICKR_KEYS_DIGEST_KEY`), same read policy as `tickr-bot/env`. About 0.40 USD a month. Never holds a broker key |
| `/srv/tickr-keys` | `store` (0700, sealed keys) and `state` (0755, read by the bot and its API), on the encrypted root disk. A rebuilt server has neither: the owner enters the key again |
| `/run/tickr-keys` | In memory, made at every boot by `systemd-tmpfiles`: `socket` and `handover` (2750, the bot's group), `report` (the bot's), and `env` from `tickr-keys-secrets.service` |

### Install on the running server (once, after the apply)

With `IID` and `send()` from "Install on the running server" in the tickr-auth section. It touches
no container and does not restart Docker; the drop-in takes effect at the next boot.
```sh
send tickr-secrets /usr/local/bin/tickr-secrets 755
send tickr-imds-block.service /etc/systemd/system/tickr-imds-block.service 644
send tickr-keys-firewall /usr/local/bin/tickr-keys-firewall 755
send tickr-keys-firewall.service /etc/systemd/system/tickr-keys-firewall.service 644
send tickr-keys-guard.service /etc/systemd/system/tickr-keys-guard.service 644
send tickr-keys-guard.timer /etc/systemd/system/tickr-keys-guard.timer 644
send tickr-keys-secrets.service /etc/systemd/system/tickr-keys-secrets.service 644
send tickr-keys-setup /usr/local/bin/tickr-keys-setup 755
send docker-tickr.conf /etc/systemd/system/docker.service.d/tickr.conf 644
ID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
  --parameters "commands=[\"/usr/local/bin/tickr-keys-setup $(terraform output -raw keys_uid)\",\"sudo -u tickr-keys curl -s -m 3 http://169.254.169.254/ || echo metadata-blocked\",\"timeout 3 bash -c '</dev/tcp/127.0.0.1/443' && echo caddy-listens\",\"sudo -u tickr-keys timeout 3 bash -c '</dev/tcp/127.0.0.1/443' 2>/dev/null && echo loopback-OPEN || echo loopback-blocked\",\"sudo -u tickr-keys curl -s -m 10 -o /dev/null https://aws.amazon.com && echo https-open\",\"sudo -u tickr ls /srv/tickr-keys/store 2>/dev/null || echo store-closed\"]" \
  --query Command.CommandId --output text)
sleep 15; aws ssm get-command-invocation --command-id "$ID" --instance-id "$IID" --query '[Status,StandardOutputContent]' --output text
```
The output must show `rules for uid … in place` for tickr-keys (and for tickr-auth, whose fence is
checked again after this one went in), `tickr-keys-setup: done`, `metadata-blocked`,
`caddy-listens` with `loopback-blocked` (root reaches Caddy's port, the account does not),
`https-open` and `store-closed`.

Filling the secret and starting the worker belong to switching broker keys on: tickr-bot
`docs/broker-keys.md`, "Switching on a server". Until then this installation changes nothing for
the bot.

## Release image

`image.tf` adds the registry `tickr-bot` (immutable tags, scanned on push, the newest
`images_kept` kept) and the role `tickr-image-push`, which only a workflow run on `main` of
`github_repo` can assume through GitHub's OIDC token: no AWS key is stored in GitHub. After the
apply, the owner sets the repository variable once (a variable, not a secret: an ARN is not a
credential):

```sh
gh variable set AWS_IMAGE_PUSH_ROLE --repo tickr-devs/tickr-bot --body "$(terraform output -raw image_push_role)"
```

From then on tickr-bot's `.github/workflows/server-image.yml` builds every change on main that touches the
image and pushes `tickr-bot:<commit>`. The server pulls with its own role (pull only). The
image's user has uid and gid `service_uid` (1500), the same as the server's `tickr` account.
A test (`tests/ops/test_server_uid.py`) keeps the two values equal. A re-run for a commit
already pushed skips the push, since tags are immutable. The job log shows the registry host,
which contains the account number: not a credential.

An account holds one OIDC provider per URL. If one for `token.actions.githubusercontent.com`
already exists, the first apply stops on it; import it once and apply again:

```sh
terraform import aws_iam_openid_connect_provider.github \
  "arn:aws:iam::$(aws sts get-caller-identity --query Account --output text):oidc-provider/token.actions.githubusercontent.com"
```

## Release on the server

A server created before `tickr-image-pull` and `registry.env` existed (the first one, 2026-11-26)
gets them once, from the Mac in `ops/aws/bot` (the script travels base64-encoded; no secret is in
it):

```sh
aws ssm send-command --instance-ids "$(terraform output -raw instance_id)" \
  --document-name AWS-RunShellScript --parameters commands="echo TICKR_IMAGE_REPOSITORY=$(terraform output -raw image_repository) > /srv/tickr/etc/registry.env && chmod 644 /srv/tickr/etc/registry.env && echo $(base64 < files/tickr-image-pull | tr -d '\n') | base64 -d > /usr/local/bin/tickr-image-pull && chmod 755 /usr/local/bin/tickr-image-pull"
```

Then, for each release:

In an SSM session, with the full commit of main whose image CI pushed:

```sh
sudo tickr-image-pull <commit>     # pull it and mark it release-<commit> in the registry
sudo /srv/tickr/bin/deploy-server.sh <commit>       # refuses unless flat (docs/deploy-server.md)
```

`tickr-image-pull` reads the repository from `/srv/tickr/etc/registry.env` (written at first
boot from the stack) and signs in to the registry only for that run, into a Docker config of its
own on `/run` (memory) that it deletes on exit, so no registry password is ever stored on the
disk (`/root/.docker/config.json` holds none). The registry keeps the newest
`images_kept` commit images and, separately, the newest `releases_kept` deployed releases: an
image tagged `release-…` is never expired by the commit-count rule, so a rollback or a rebuilt
server can always pull it. The server role may add a tag to an image already in the registry,
but cannot upload layers or delete; tags are immutable.
