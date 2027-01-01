# The owner's bot server (docs/backlog.md T15; plan https://claude.ai/artifact/QhzoePqMNyeqFeYwUga59C).
# One always-on machine in the default VPC: the bot, the API behind HTTPS, and their data disk.
# Isolated from the training stack: its role reads only the bot's own secret, the research user's
# rules cover only machines tagged tickr:role=training, and the training machines cannot read
# this secret. No SSH: sessions go through SSM, and the only open port is 443.
#
# One server per Terraform workspace: `default` is the first server, every other workspace is a
# further user's, with its own state, disks, secrets, address and alarms (README, "A server for
# another user"). What the servers share (the image registry, the snapshot rule, the account
# service) is created by the first one only.
#
# Applying this stack starts a paid machine: only after the owner's yes on a named sum.

data "aws_caller_identity" "me" {}

data "aws_partition" "current" {}

locals {
  account   = data.aws_caller_identity.me.account_id
  partition = data.aws_partition.current.partition
  role_tag  = "bot"
  first     = terraform.workspace == "default"
  # Ends every name of a further server ("-second"); the first server's names have no ending.
  suffix    = local.first ? "" : "-${terraform.workspace}"
  bot       = "tickr-bot${local.suffix}"
  namespace = "Tickr/Bot${local.suffix}"
  subnet_id = coalesce(var.subnet_id, sort(data.aws_subnets.default.ids)[0])
  runtime_files = ["tickr-secrets", "tickr-secrets.service", "tickr-heartbeat",
    "tickr-heartbeat.service", "tickr-heartbeat.timer", "Caddyfile", "caddy-tickr.conf",
    "tickr-image-pull", "tickr-imds-block.service", "tickr-auth-secrets.service",
    "tickr-auth-setup", "tickr-auth-firewall", "tickr-auth-firewall.service", "tickr-auth-guard.service",
    "tickr-auth-guard.timer", "tickr-auth-mail.socket", "tickr-auth-mail.service", "tickr-keys-setup", "tickr-keys-firewall", "tickr-keys-firewall.service",
    "tickr-keys-guard.service", "tickr-keys-guard.timer", "tickr-keys-secrets.service",
  "docker-tickr.conf"]
}

data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

data "aws_subnet" "bot" {
  id = local.subnet_id
}

data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

# --- Secret ---------------------------------------------------------------------------------

# The bot's credential variables (Webull app key and secret, Telegram token and chat id, Massive
# key) as one JSON object {"NAME": "value"}. Created empty: the owner puts the first server's
# value from the Mac (README), a further server's stays empty (its broker key is entered on the
# site, its alerts go by push). Terraform never holds the value. Only the server role may read it.
resource "aws_secretsmanager_secret" "bot_env" {
  name        = "${local.bot}/env"
  description = "Tickr bot credential variables, JSON object of NAME to value; read only by the bot server role"
}

# Identity policies alone would let any account admin read the value too. This resource policy
# denies reading it to every principal but the server role. The owner still writes it
# (PutSecretValue) and can change this policy as account admin, which CloudTrail records.
data "aws_iam_policy_document" "bot_env" {
  statement {
    sid       = "OnlyTheServerReads"
    effect    = "Deny"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = ["*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnNotEquals"
      variable = "aws:PrincipalArn"
      values   = [aws_iam_role.bot.arn]
    }
  }
}

resource "aws_secretsmanager_secret_policy" "bot_env" {
  secret_arn = aws_secretsmanager_secret.bot_env.arn
  policy     = data.aws_iam_policy_document.bot_env.json
}

# The Apple push key and its ids (TICKR_APNS_KEY_ID, TICKR_APNS_TEAM_ID, TICKR_APNS_KEY) as a
# second JSON object. Kept apart from tickr-bot/env because nobody but the server can read that
# one, so adding names to it would mean rewriting every value; this one is written whole on its
# own. tickr-secrets merges both into one env file and refuses a name present in both. Read only
# by the server and the off-server alarm function (policy below).
resource "aws_secretsmanager_secret" "bot_apns" {
  name        = "${local.bot}/apns"
  description = "Tickr bot Apple push key variables, JSON object of NAME to value; read only by the bot server role and the off-server alarm function"
}

# The same deny as tickr-bot/env, with the off-server alarm function (offsite.tf) as a second
# reader: it signs its pushes with this key. It never reads tickr-bot/env.
data "aws_iam_policy_document" "bot_apns" {
  statement {
    sid       = "OnlyTheServerAndTheAlarmRead"
    effect    = "Deny"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = ["*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnNotEquals"
      variable = "aws:PrincipalArn"
      values   = [aws_iam_role.bot.arn, aws_iam_role.offsite.arn]
    }
  }
}

resource "aws_secretsmanager_secret_policy" "bot_apns" {
  secret_arn = aws_secretsmanager_secret.bot_apns.arn
  policy     = data.aws_iam_policy_document.bot_apns.json
}

# The Massive key (MASSIVE_API_KEY) as a JSON object of its own, for the same reason as
# tickr-bot/apns: tickr-bot/env cannot be read back to add a name to it. Written whole by the
# owner from his Mac (README) and merged by tickr-secrets; same read policy as tickr-bot/env.
resource "aws_secretsmanager_secret" "bot_massive" {
  name        = "${local.bot}/massive"
  description = "Tickr bot Massive key variable, JSON object of NAME to value; read only by the bot server role"
}

resource "aws_secretsmanager_secret_policy" "bot_massive" {
  secret_arn = aws_secretsmanager_secret.bot_massive.arn
  policy     = data.aws_iam_policy_document.bot_env.json
}

# tickr-auth's credential variables (its grant signing key, data key, revoke token) as one JSON
# object {"NAME": "value"}: a secret of its own, written into /run/tickr-auth/env for the
# tickr-auth account only, so the bot's account never holds them. Created empty and filled by the
# owner (README, tickr-auth); same read policy as tickr-bot/env.
resource "aws_secretsmanager_secret" "auth_env" {
  count       = local.first ? 1 : 0
  name        = "tickr-auth/env"
  description = "tickr-auth credential variables, JSON object of NAME to value; read only by the bot server role"
}

resource "aws_secretsmanager_secret_policy" "auth_env" {
  count      = local.first ? 1 : 0
  secret_arn = aws_secretsmanager_secret.auth_env[0].arn
  policy     = data.aws_iam_policy_document.bot_env.json
}

# The credentials worker's own secrets (its private key that opens a broker key sealed on the site,
# the key its store is sealed with, the key of its account digests) as one JSON object
# {"NAME": "value"}, written into /run/tickr-keys/env for the tickr-keys account only. Created empty
# and filled by the owner (README, "Broker keys worker"); same read policy as tickr-bot/env. The
# broker keys themselves are never here.
resource "aws_secretsmanager_secret" "keys_env" {
  name        = "tickr-keys${local.suffix}/env"
  description = "Broker keys worker's credential variables, JSON object of NAME to value; read only by the bot server role"
}

resource "aws_secretsmanager_secret_policy" "keys_env" {
  secret_arn = aws_secretsmanager_secret.keys_env.arn
  policy     = data.aws_iam_policy_document.bot_env.json
}

# --- Machine role ---------------------------------------------------------------------------

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "bot" {
  name               = "${local.bot}-server"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

# SSM agent: sessions and commands, no SSH key anywhere.
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.bot.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "bot" {
  statement {
    sid     = "ReadOwnSecret"
    actions = ["secretsmanager:GetSecretValue"]
    resources = concat([
      aws_secretsmanager_secret.bot_env.arn,
      aws_secretsmanager_secret.bot_apns.arn,
      aws_secretsmanager_secret.bot_massive.arn,
      aws_secretsmanager_secret.keys_env.arn,
    ], aws_secretsmanager_secret.auth_env[*].arn, aws_secretsmanager_secret.auth_mail[*].arn)
  }
  # The managed SSM policy allows reading any parameter; the server needs none.
  statement {
    sid       = "NoParameters"
    effect    = "Deny"
    actions   = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
    resources = ["*"]
  }
  # The heartbeat copies the off-server alarm's file (offsite.tf), one object only.
  statement {
    sid       = "OffsiteFile"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.offsite.arn}/${local.offsite_object}"]
  }
  # The off-server heartbeat and tickr-auth's guard alert write one metric namespace only.
  statement {
    sid       = "Heartbeat"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = [local.namespace]
    }
  }
}

resource "aws_iam_role_policy" "bot" {
  name   = "bot-server"
  role   = aws_iam_role.bot.id
  policy = data.aws_iam_policy_document.bot.json
}

resource "aws_iam_instance_profile" "bot" {
  name = "${local.bot}-server"
  role = aws_iam_role.bot.name
}

# --- Network --------------------------------------------------------------------------------

resource "aws_security_group" "bot" {
  name        = local.bot
  description = "Bot server: HTTPS in only when expose_api is on, all out"
  vpc_id      = data.aws_vpc.default.id

  dynamic "ingress" {
    for_each = var.expose_api ? [443] : []
    content {
      description = "HTTPS to Caddy, also the Lets Encrypt TLS-ALPN challenge"
      from_port   = ingress.value
      to_port     = ingress.value
      protocol    = "tcp"
      cidr_blocks = ["0.0.0.0/0"]
    }
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Fixed address: the domain's A record and the Webull key binding point at it.
resource "aws_eip" "bot" {
  domain = "vpc"
  tags = {
    Name = local.bot
  }
}

resource "aws_eip_association" "bot" {
  allocation_id = aws_eip.bot.id
  instance_id   = aws_instance.bot.id
}

# --- Disks and server -----------------------------------------------------------------------

resource "aws_ebs_volume" "data" {
  availability_zone = data.aws_subnet.bot.availability_zone
  size              = var.data_disk_gb
  type              = "gp3"
  encrypted         = true
  tags = {
    Name           = "${local.bot}-data"
    "tickr:role"   = local.role_tag
    "tickr:backup" = "nightly"
  }
  # The database lives here: an apply must never delete it.
  lifecycle {
    prevent_destroy = true
  }
}

# tickr-auth's store on a disk of its own: encrypted, kept on every apply, snapshotted nightly
# with the data disk (same tag), and never mounted into the bot's containers. Its own disk, not a
# folder on the data disk, so a restore of one service never rolls back the other.
resource "aws_ebs_volume" "auth" {
  count             = local.first ? 1 : 0
  availability_zone = data.aws_subnet.bot.availability_zone
  size              = var.auth_disk_gb
  type              = "gp3"
  encrypted         = true
  tags = {
    Name           = "tickr-auth-data"
    "tickr:role"   = local.role_tag
    "tickr:backup" = "nightly"
  }
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_volume_attachment" "auth" {
  count       = local.first ? 1 : 0
  device_name = "/dev/sdg"
  volume_id   = aws_ebs_volume.auth[0].id
  instance_id = aws_instance.bot.id
  # Detaching under a running store risks it, never forced. Removing this attachment stops the
  # whole bot server first (stop_instance_before_detaching), so it is done only while flat.
  stop_instance_before_detaching = true
}

resource "aws_instance" "bot" {
  ami                    = data.aws_ssm_parameter.ubuntu.value
  instance_type          = var.instance_type
  subnet_id              = local.subnet_id
  vpc_security_group_ids = [aws_security_group.bot.id]
  iam_instance_profile   = aws_iam_instance_profile.bot.name
  # A console click or a stray apply must not delete the bot server.
  disable_api_termination = true

  root_block_device {
    volume_size           = var.root_disk_gb
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  # Burstable types (t3): "unlimited" keeps full CPU when the bot needs it (a throttled bot at the
  # open is worse than a few dollars); CPU above the baseline is billed, at most about $0.05 per
  # vCPU-hour, which the account budget mail covers. Ignored by non-burstable types.
  credit_specification {
    cpu_credits = "unlimited"
  }

  # Hop limit 1: a container on a Docker bridge network cannot reach the metadata service. The
  # Ubuntu image's default is 2. The bot's own containers use host networking, which a hop limit
  # cannot stop: files/tickr-imds-block.service refuses the address to their user instead.
  # Changed in place on a running server (no stop).
  metadata_options {
    http_tokens                 = "required"
    http_endpoint               = "enabled"
    http_put_response_hop_limit = 1
  }

  # Gzipped: the script with its runtime files is over EC2's 16 KB user-data limit as plain text.
  # cloud-init recognises gzip and unpacks it before running the script.
  user_data_base64 = base64gzip(templatefile("${path.module}/user-data.sh", {
    data_volume_id    = aws_ebs_volume.data.id
    aws_cli_version   = var.installers.aws_cli_version
    aws_cli_sha256    = var.installers.aws_cli_sha256
    bot_domain        = var.bot_domain
    region            = var.region
    image_repository  = local.image_repository.url
    service_uid       = var.service_uid
    auth_uid          = var.auth_uid
    keys_uid          = var.keys_uid
    auth_port         = var.auth_port
    auth_revoke_port  = var.auth_revoke_port
    auth_volume_id    = local.first ? aws_ebs_volume.auth[0].id : ""
    suffix            = local.suffix
    offsite_bucket    = local.offsite_bucket
    offsite_file      = var.offsite_alarm_file
    offsite_max_bytes = var.offsite_max_bytes
    # Runtime files (files/) as one bundle, each after a line "#==> NAME", gzipped and passed as
    # base64 so the template never interprets their text. One gzip over all of them compresses
    # far better than one per file, and lines that are only a comment ("# ..." or a bare "#", never
    # "#!") are left out: both keep the whole under EC2's limit (user-data.sh unpacks it;
    # ops/aws/checks/user_data_size.py renders it the same way).
    files = base64gzip(join("", [for name in local.runtime_files :
    "#==> ${name}\n${replace(file("${path.module}/files/${name}"), "/(?m)^[ \\t]*#( .*)?\\n/", "")}"]))
  }))

  tags = {
    Name         = local.bot
    "tickr:role" = local.role_tag
  }

  # A new Ubuntu image or a changed first-boot script must not stop or replace the running bot
  # on the next apply. Both take effect only on a deliberate rebuild (README).
  lifecycle {
    # user_data and user_data_base64 both: the running server was created with plain user_data,
    # so moving to the gzipped form must not count as a change either.
    ignore_changes = [ami, user_data, user_data_base64]
    precondition {
      condition     = can(regex("^[a-z][a-z0-9]{0,11}$", terraform.workspace))
      error_message = "The workspace names the server: up to 12 small letters and digits, a letter first."
    }
    precondition {
      condition     = local.first == (var.bot_domain == var.first_bot_domain)
      error_message = "Only the first server (workspace default) answers at first_bot_domain: give this workspace its own bot_domain."
    }
  }
}

resource "aws_volume_attachment" "data" {
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.data.id
  instance_id = aws_instance.bot.id
  # Detaching under a running database risks it: stop the bot first, never force.
  stop_instance_before_detaching = true
}

# --- Nightly snapshots of the data disk -----------------------------------------------------

# One rule for every server: it takes each volume tagged tickr:backup=nightly in the account.

data "aws_iam_policy_document" "dlm_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "dlm" {
  count              = local.first ? 1 : 0
  name               = "tickr-bot-snapshots"
  assume_role_policy = data.aws_iam_policy_document.dlm_assume.json
}

resource "aws_iam_role_policy_attachment" "dlm" {
  count      = local.first ? 1 : 0
  role       = aws_iam_role.dlm[0].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

resource "aws_dlm_lifecycle_policy" "data" {
  count              = local.first ? 1 : 0
  description        = "Tickr bot data disk nightly"
  execution_role_arn = aws_iam_role.dlm[0].arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags = {
      "tickr:backup" = "nightly"
    }

    schedule {
      name      = "nightly"
      copy_tags = true

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = [var.snapshot_time_utc]
      }

      retain_rule {
        count = var.snapshot_keep_days
      }
    }
  }
}

# --- Machine alarms -------------------------------------------------------------------------

resource "aws_sns_topic" "alarms" {
  name = "${local.bot}-alarms"
}

resource "aws_sns_topic_subscription" "owner" {
  topic_arn = aws_sns_topic.alarms.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# AWS host failure: move the server to healthy hardware (same id, address and disks), and mail.
resource "aws_cloudwatch_metric_alarm" "system_check" {
  alarm_name          = "${local.bot}-system-check"
  alarm_description   = "Bot server: AWS hardware check failed; the server is recovered onto new hardware"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_System"
  dimensions          = { InstanceId = aws_instance.bot.id }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  alarm_actions       = ["arn:${local.partition}:automate:${var.region}:ec2:recover", aws_sns_topic.alarms.arn]
  ok_actions          = [aws_sns_topic.alarms.arn]
}

# Operating system hung or out of memory: mail only. A reboot is a decision for the owner, since
# the bot may hold a position.
resource "aws_cloudwatch_metric_alarm" "instance_check" {
  alarm_name          = "${local.bot}-instance-check"
  alarm_description   = "Bot server: the operating system does not answer AWS's check"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_Instance"
  dimensions          = { InstanceId = aws_instance.bot.id }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  alarm_actions       = [aws_sns_topic.alarms.arn]
  ok_actions          = [aws_sns_topic.alarms.arn]
}

# Extra CPU billed: with cpu_credits "unlimited" a t3 running above its baseline for long is
# charged for the surplus credits. Any charge in an hour mails the owner, so the server's size
# is revisited on measured load instead of being found on the bill.
resource "aws_cloudwatch_metric_alarm" "cpu_surplus_charged" {
  alarm_name          = "${local.bot}-cpu-surplus-charged"
  alarm_description   = "Bot server: CPU above the t3 baseline was billed this hour (unlimited credits)"
  namespace           = "AWS/EC2"
  metric_name         = "CPUSurplusCreditsCharged"
  dimensions          = { InstanceId = aws_instance.bot.id }
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alarms.arn]
  ok_actions          = [aws_sns_topic.alarms.arn]
}

# --- Off-server heartbeat -------------------------------------------------------------------

# The server sends a high-resolution point every heartbeat_seconds while it and its local API
# answer (files/tickr-heartbeat). No point at all for heartbeat_missing_seconds = the server is
# down, hung or cut off: mail the owner, and the off-server alarm (offsite.tf) sends Telegram and
# the pushes. The bot's own watchdog runs on this server and cannot report that. Missing data
# counts as breaching, so a server that never started sending alarms too.
resource "aws_cloudwatch_metric_alarm" "heartbeat" {
  alarm_name          = "${local.bot}-heartbeat"
  alarm_description   = "Bot server: no heartbeat for ${var.heartbeat_missing_seconds} seconds (server or its API down, hung or cut off)"
  namespace           = local.namespace
  metric_name         = "Heartbeat"
  statistic           = "SampleCount"
  period              = var.heartbeat_seconds
  evaluation_periods  = var.heartbeat_missing_seconds / var.heartbeat_seconds
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alarms.arn]
  ok_actions          = [aws_sns_topic.alarms.arn]
}

# --- tickr-auth guard -----------------------------------------------------------------------

# files/tickr-auth-firewall --guard sends one point whenever it finds tickr-auth's firewall rules
# or settings not in place and stops tickr-auth (every minute while that lasts, and when
# tickr-auth-firewall.service fails at boot). Any point mails the owner; minutes without one count
# as fine, so the alarm returns to OK, and mails again, a minute after the rules are back.
resource "aws_cloudwatch_metric_alarm" "auth_guard" {
  count               = local.first ? 1 : 0
  alarm_name          = "tickr-bot-auth-guard"
  alarm_description   = "Bot server: tickr-auth's firewall rules were not in place, so tickr-auth was stopped (sign-ins through api.tickr.bot/auth/v1 fail until it is fixed and started again)"
  namespace           = local.namespace
  metric_name         = "AuthGuardStopped"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alarms.arn]
  ok_actions          = [aws_sns_topic.alarms.arn]
}
