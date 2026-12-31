variable "region" {
  description = "AWS region of the bot server (us-east-1, next to Webull's and Massive's US endpoints)."
  type        = string
  default     = "us-east-1"
}

variable "instance_type" {
  description = "Bot server type, the one setting to resize the server. The smallest type that may fit, watched, instead of a week of measurements first: t3.small (2 vCPU, 2 GB, about $15 a month on-demand; t3.medium has 4 GB for about $30). Signs it is too small: alarm tickr-bot-cpu-surplus-charged (CPU billed above the baseline) or tickr-bot-heartbeat (the server or the API stopped answering, e.g. the API container killed for memory; the bot's own process killed for memory is reported by its watchdog on Telegram, not by an AWS alarm). Read free -m and docker stats --no-stream while bot, API and watchdog run, and in the first trading session, and write the peak here. Grow it when the live model and the Massive feed are switched on (spec thread estimate: models 1-3 GB in memory). A change stops and starts the server on apply: only while flat."
  type        = string
  default     = "t3.small"
}

variable "subnet_id" {
  description = "Subnet of the server; null = the first default subnet (sorted by id). The data volume is created in the same zone, so changing it later means moving the data."
  type        = string
  default     = null
}

variable "root_disk_gb" {
  description = "Root disk in GB: system, Docker images and container logs."
  type        = number
  default     = 30
}

variable "data_disk_gb" {
  description = "Data disk in GB, mounted at /srv/tickr/data: the bot's data folder ([run] data_dir: SQLite database, archives, Webull token). Separate from the root disk so the server can be rebuilt without touching it. 30 since 2026-11-27 (6.9 GB used then, of 100): growing it is online (raise this, apply, then resize2fs in an SSM session); EBS cannot shrink a disk, so a smaller one is a new disk and a copy (README)."
  type        = number
  default     = 30
}

variable "snapshot_keep_days" {
  description = "Nightly snapshots of the data disk kept, in days (one snapshot a night)."
  type        = number
  default     = 7
}

variable "snapshot_time_utc" {
  description = "Time of the nightly data-disk snapshot, HH:MM UTC. DLM starts within an hour of it: 06:00 UTC = 01:00 or 02:00 New York, after the post-market session and clear of the 03:30 preflight."
  type        = string
  default     = "06:00"
}

variable "bot_domain" {
  description = "Name the apps reach the bot at over HTTPS (Caddy's certificate name). Its A record at Namecheap points at the server_address output; the API's remote_hosts_file must list it."
  type        = string
  default     = "api.tickr.bot"
}

variable "first_bot_domain" {
  description = "Name of the first server (workspace default), whose apply it must equal bot_domain in; every other workspace is refused while its bot_domain is this one, so a further server never takes the first one's certificate. Read by the server's precondition."
  type        = string
  default     = "api.tickr.bot"
}

variable "heartbeat_seconds" {
  description = "Period of the tickr-bot-heartbeat alarm in seconds. The server sends a high-resolution point every 10 seconds (files/tickr-heartbeat.timer), which fills a period of either value CloudWatch takes for a high-resolution alarm, 10 or 30."
  type        = number
  default     = 10
  validation {
    condition     = contains([10, 30], var.heartbeat_seconds)
    error_message = "heartbeat_seconds must be 10 or 30 (CloudWatch high-resolution alarm periods)."
  }
}

variable "heartbeat_missing_seconds" {
  description = "Seconds without a single heartbeat point before the tickr-bot-heartbeat alarm fires (mail, and the off-server alarm's Telegram message and pushes): tickr-bot [runtime] watchdog_status_stale_seconds, the watchdog's measure of a silent bot (CI job server-uids compares them). A positive multiple of heartbeat_seconds; one late point never fires it."
  type        = number
  default     = 60
  validation {
    condition     = var.heartbeat_missing_seconds > 0 && var.heartbeat_missing_seconds % var.heartbeat_seconds == 0
    error_message = "heartbeat_missing_seconds must be a positive multiple of heartbeat_seconds."
  }
}

variable "offsite_alarm_file" {
  description = "Name of the off-server alarm's file in the bot's data folder (/srv/tickr/data), and of its copy in the offsite bucket: tickr-bot config/bot.toml [offsite_alarm] file (CI job server-uids compares them). A plain file name: it goes into an IAM resource, a shell line and a path root reads."
  type        = string
  default     = "offsite-alarm.json"
  validation {
    condition     = can(regex("^[A-Za-z0-9_-][A-Za-z0-9._-]*$", var.offsite_alarm_file))
    error_message = "offsite_alarm_file must be a plain file name (letters, digits, '.', '_', '-'; not starting with '.')."
  }
}

variable "offsite_max_bytes" {
  description = "Largest off-server alarm file in bytes the heartbeat copies to the bucket (files/tickr-heartbeat); a larger one is refused and journaled. The file holds about 1 KB per device and, while a Live Activity is live, its last content: well under this."
  type        = number
  default     = 65536
  validation {
    condition     = var.offsite_max_bytes > 0 && floor(var.offsite_max_bytes) == var.offsite_max_bytes
    error_message = "offsite_max_bytes must be a positive whole number."
  }
}

variable "offsite_refresh_seconds" {
  description = "Seconds after which the bot's watchdog rewrites an unchanged off-server alarm file, so its written_at stays fresh: tickr-bot config/bot.toml [offsite_alarm] refresh_seconds (CI job server-uids compares them). Read here only to check offsite_max_age_seconds."
  type        = number
  default     = 60
}

variable "offsite_fallback_text" {
  description = "Telegram text the off-server alarm function sends when the bucket holds no readable file (the server never wrote one): the bot's own text is in the file otherwise."
  type        = string
  default     = "Tickr.bot server silent: no heartbeat from the bot server. Check it in AWS."
}

variable "offsite_max_age_seconds" {
  description = "Oldest off-server alarm file, in seconds since its written_at, whose pushes the function still sends; older (the watchdog stopped before the server) sends Telegram only. Above offsite_refresh_seconds plus heartbeat_missing_seconds (checked) plus the copy's few seconds, so a file from a watchdog that ran until the server died is always fresh enough."
  type        = number
  default     = 300
  validation {
    condition     = var.offsite_max_age_seconds > var.offsite_refresh_seconds + var.heartbeat_missing_seconds
    error_message = "offsite_max_age_seconds must be above offsite_refresh_seconds plus heartbeat_missing_seconds."
  }
}

variable "offsite_send_seconds" {
  description = "Deadline in seconds for each call the off-server alarm function makes (the S3 read with its body, each secret read, the Telegram call, each APNs push); a call past it is logged as a timeout, never retried. A run makes at most three in a row (S3, then a secret, then Telegram or the pushes), so three of them must stay below offsite_timeout_seconds for the run to end with its log line."
  type        = number
  default     = 8
  validation {
    condition     = var.offsite_send_seconds > 0 && var.offsite_send_seconds * 3 < var.offsite_timeout_seconds
    error_message = "offsite_send_seconds must be positive and three of it below offsite_timeout_seconds."
  }
}

variable "offsite_timeout_seconds" {
  description = "Seconds the off-server alarm function may run: the S3 read, then Telegram and the pushes at once (each a secret read and its calls), each call within offsite_send_seconds."
  type        = number
  default     = 30
}

variable "offsite_memory_mb" {
  description = "Memory of the off-server alarm function in MB, the smallest Lambda size; it holds one small JSON file."
  type        = number
  default     = 128
}

variable "offsite_log_days" {
  description = "Days the off-server alarm function's log lines (counts, HTTP statuses, Apple's reason words; never a token or text) are kept."
  type        = number
  default     = 30
}

variable "service_uid" {
  description = "uid and gid of the server's tickr account. Must equal TICKR_UID and TICKR_GID in tickr-bot .github/workflows/server-image.yml, which builds the image's user with them, and [broker_keys] reader_uid in tickr-bot config/bot.toml, the uid the credentials worker accepts on its socket (CI job server-uids checks both)."
  type        = number
  default     = 1500
}

variable "github_repo" {
  description = "GitHub repository whose main-branch workflow may push the release image (OIDC trust of role tickr-image-push), exactly as the OIDC subject names it. The organisation uses immutable ids in the subject (owner@owner_id/name@repo_id), read from CloudTrail on 2026-11-26; since the repo split on 2026-11-27 the repository is tickr-bot (id 1474696769, was Tickr 1458033118); the ids are public, not credentials."
  type        = string
  default     = "tickr-devs@357523297/tickr-bot@1474696769"
}

variable "images_kept" {
  description = "Release images kept in the registry; older ones expire. One per merged change that touches the image."
  type        = number
  default     = 60
}

variable "alert_email" {
  description = "Address the server alarms (machine checks failed, heartbeat missing) are mailed to. Personal data: pass it at apply time (-var or an untracked tfvars file), never commit it. AWS mails a confirmation link once."
  type        = string
}

variable "installers" {
  description = "Installers user-data.sh downloads and runs as root, each pinned to one version and refused unless its file has this sha256. aws_cli_version: AWS CLI v2 release (https://awscli.amazonaws.com/awscli-exe-linux-x86_64-<version>.zip); aws_cli_sha256: sha256 of that zip. Same values as the training stack; move both together."
  type = object({
    aws_cli_version = string
    aws_cli_sha256  = string
  })
  default = {
    aws_cli_version = "2.39.0"
    aws_cli_sha256  = "6c89ce7ed7bc0a2520e2bc3eeedfea4e2eb2e7da2836860c9471871408404036"
  }
  validation {
    condition     = can(regex("^[0-9a-f]{64}$", var.installers.aws_cli_sha256))
    error_message = "installers: aws_cli_sha256 must be 64 lowercase hex characters."
  }
}

variable "expose_api" {
  description = "Open port 443 to the internet so the apps reach the API through Caddy. Stays false until the API refuses repeated bad tokens per address, its error paths leak nothing (PR 794), and the owner has decided which commands may be reached from the internet."
  type        = bool
  default     = false
}

variable "releases_kept" {
  description = "Deployed releases (tag release-<commit>) kept in the registry for rollback and rebuilds; the oldest beyond this expire. Counts deploys, not merges."
  type        = number
  default     = 20
}

variable "auth_uid" {
  description = "uid and gid of the server's tickr-auth account, which runs the tickr-auth container. Must equal TICKR_AUTH_UID in tickr-bot .github/workflows/server-image.yml (checked by this repo's CI) and differ from service_uid, so neither service can read the other's env file or data. Read by user-data.sh and files/tickr-auth-firewall."
  type        = number
  default     = 1501
  validation {
    condition     = var.auth_uid != var.service_uid
    error_message = "auth_uid must differ from service_uid."
  }
}

variable "keys_uid" {
  description = "uid and gid of the server's tickr-keys account, which runs the credentials worker (tickr-bot ops/keys/compose.yaml) from the bot's image. Must equal [broker_keys] worker_uid in tickr-bot config/bot.toml (CI job server-uids checks) and differ from service_uid and auth_uid, so no other service can read the broker keys' store or secrets. Read by user-data.sh (files/tickr-keys-setup)."
  type        = number
  default     = 1502
  validation {
    condition     = !contains([var.service_uid, var.auth_uid], var.keys_uid)
    error_message = "keys_uid must differ from service_uid and auth_uid."
  }
}

variable "auth_port" {
  description = "Loopback TCP port tickr-auth listens on. Must equal tickr-bot config/auth.toml [server] listen_port (checked by this repo's CI). Read by Caddy (the /auth/v1 route) and files/tickr-auth-firewall."
  type        = number
  default     = 8770
}

variable "auth_revoke_port" {
  description = "Loopback TCP port of the trading API's revoke route, one of the two ports tickr-auth may connect to (the other is its mail relay's, files/tickr-auth-mail.socket). Must equal the port in tickr-bot config/auth.toml [revoke] url (checked by this repo's CI). Read by files/tickr-auth-firewall."
  type        = number
  default     = 8771
}

variable "auth_mail_from" {
  description = "The one address tickr-auth's mail may come from. Must equal tickr-bot config/auth.toml [email] sender (checked by this repo's CI), on a domain SES has verified (ops/aws/web). Read by mail.tf."
  type        = string
  default     = "signin@tickr.bot"
  validation {
    condition     = can(regex("^[a-z0-9.-]+@[a-z0-9.-]+$", var.auth_mail_from))
    error_message = "auth_mail_from must be one plain address."
  }
}

variable "feed_uid" {
  description = "uid and gid of the first server's tickr-feed account, which runs the shared market feed (tickr-bot ops/feedshare/compose.yaml takes it as TICKR_FEED_UID, so the image holds no copy). Must differ from service_uid, auth_uid and keys_uid, so no other service can read its secrets. Read by the README's tickr-feed-setup command (output feed_uid)."
  type        = number
  default     = 1503
  validation {
    condition     = !contains([var.service_uid, var.auth_uid, var.keys_uid], var.feed_uid)
    error_message = "feed_uid must differ from service_uid, auth_uid and keys_uid."
  }
}

variable "feed_port" {
  description = "Loopback TCP port the shared market feed is published on. Must equal tickr-bot config/feed-share.toml [server] listen_port (CI job server-uids checks) and differ from auth_port and auth_revoke_port. Read by the README's tickr-feed-setup command (output feed_port), which puts it into Caddy's route."
  type        = number
  default     = 8780
  validation {
    condition     = !contains([var.auth_port, var.auth_revoke_port], var.feed_port)
    error_message = "feed_port must differ from auth_port and auth_revoke_port."
  }
}

variable "auth_disk_gb" {
  description = "Size of tickr-auth's own encrypted data disk, GiB (its SQLite store: accounts, passkeys, sessions; kilobytes to a few MB). 1 is gp3's minimum, about 0.08 USD a month."
  type        = number
  default     = 1
}
