# --- Off-server alarm -----------------------------------------------------------------------
#
# Nothing on a bot server that is down can tell anyone. The heartbeat alarm (main.tf) mails the
# owner; this function, outside the server, also sends a Telegram message, an alert push to every
# device and the Live Activity's red silent-bot alarm (offsite/index.mjs). What it sends comes
# from the bot's watchdog (tickr-bot runtime/offsite.py), which writes it to the data folder; the
# heartbeat copies it to the bucket below whenever it changed (files/tickr-heartbeat).
#
# Monthly cost: the high-resolution heartbeat alarm about $0.30, the Telegram secret $0.40, the
# bucket's writes (at most one a minute, while prices move) about $0.22; the function's runs, its
# logs and the metric's points stay inside AWS's free tier.

locals {
  offsite_bucket = "${local.bot}-offsite-${local.account}"
  # The object takes the file's own name.
  offsite_object = var.offsite_alarm_file
}

# The latest file: device push tokens (personal data) and texts, no credential. Private,
# encrypted, written by the server role and read by the function only.
resource "aws_s3_bucket" "offsite" {
  bucket = local.offsite_bucket
}

resource "aws_s3_bucket_public_access_block" "offsite" {
  bucket                  = aws_s3_bucket.offsite.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "offsite" {
  bucket = aws_s3_bucket.offsite.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "offsite" {
  bucket = aws_s3_bucket.offsite.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# The Telegram bot token and chat id (TICKR_TELEGRAM_BOT_TOKEN, TICKR_TELEGRAM_CHAT_ID, the
# operator's, as in the first server's tickr-bot/env) as one JSON object. A secret of its
# own: the function must never read tickr-bot/env, which holds the broker keys. Created empty and
# filled by the owner (README).
resource "aws_secretsmanager_secret" "offsite_telegram" {
  name        = "${local.bot}/offsite-telegram"
  description = "Telegram variables of the off-server alarm, JSON object of NAME to value; read only by the off-server alarm function"
}

data "aws_iam_policy_document" "offsite_telegram" {
  statement {
    sid       = "OnlyTheAlarmReads"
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
      values   = [aws_iam_role.offsite.arn]
    }
  }
}

resource "aws_secretsmanager_secret_policy" "offsite_telegram" {
  secret_arn = aws_secretsmanager_secret.offsite_telegram.arn
  policy     = data.aws_iam_policy_document.offsite_telegram.json
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "offsite" {
  name               = "${local.bot}-offsite-alarm"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

data "aws_iam_policy_document" "offsite" {
  statement {
    sid       = "ReadTheFile"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.offsite.arn}/${local.offsite_object}"]
  }
  statement {
    sid       = "ReadPushKeyAndTelegram"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.bot_apns.arn, aws_secretsmanager_secret.offsite_telegram.arn]
  }
  statement {
    sid       = "OwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.offsite.arn}:*"]
  }
}

resource "aws_iam_role_policy" "offsite" {
  name   = "offsite-alarm"
  role   = aws_iam_role.offsite.id
  policy = data.aws_iam_policy_document.offsite.json
}

resource "aws_cloudwatch_log_group" "offsite" {
  name              = "/aws/lambda/${local.bot}-offsite-alarm"
  retention_in_days = var.offsite_log_days
}

data "archive_file" "offsite" {
  type        = "zip"
  source_file = "${path.module}/offsite/index.mjs"
  output_path = "${path.module}/.build/offsite-alarm.zip"
}

resource "aws_lambda_function" "offsite" {
  function_name    = "${local.bot}-offsite-alarm"
  description      = "Bot server heartbeat missing: Telegram, alert pushes and the Live Activity's silent alarm"
  role             = aws_iam_role.offsite.arn
  runtime          = "nodejs22.x"
  handler          = "index.handler"
  filename         = data.archive_file.offsite.output_path
  source_code_hash = data.archive_file.offsite.output_base64sha256
  timeout          = var.offsite_timeout_seconds
  memory_size      = var.offsite_memory_mb
  environment {
    variables = {
      ALARM           = aws_cloudwatch_metric_alarm.heartbeat.alarm_name
      BUCKET          = aws_s3_bucket.offsite.id
      OBJECT          = local.offsite_object
      APNS_SECRET     = aws_secretsmanager_secret.bot_apns.name
      TELEGRAM_SECRET = aws_secretsmanager_secret.offsite_telegram.name
      FALLBACK_TEXT   = var.offsite_fallback_text
      MAX_AGE_SECONDS = var.offsite_max_age_seconds
      SEND_SECONDS    = var.offsite_send_seconds
    }
  }
  depends_on = [aws_cloudwatch_log_group.offsite, aws_iam_role_policy.offsite]
}

# One run per alarm: Lambda retries an asynchronous run that failed or timed out twice by default,
# which would send the Telegram message and the pushes again.
resource "aws_lambda_function_event_invoke_config" "offsite" {
  function_name          = aws_lambda_function.offsite.function_name
  maximum_retry_attempts = 0
}

resource "aws_sns_topic_subscription" "offsite" {
  topic_arn = aws_sns_topic.alarms.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.offsite.arn
}

resource "aws_lambda_permission" "offsite" {
  statement_id  = "AlarmsTopic"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.offsite.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.alarms.arn
}
