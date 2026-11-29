# Independent deadline for the one-time spot labels machine (README). The in-guest power-off can
# fail, so before each run-instances the owner arms a one-time EventBridge Scheduler entry in the
# group below. At the approved time it invokes the Lambda, which terminates every instance tagged
# <approval_tag_key>=<approval id>, waits until they are terminated and sends Telegram on any
# failure. The training resources (tickr-bot ops/aws/training) are referenced by name only.

data "aws_caller_identity" "me" {}

data "aws_partition" "current" {}

# Created by tickr-bot ops/aws/training; read by name so this stack needs no remote state.
data "aws_launch_template" "labels" {
  name = var.labels_launch_template
}

# Created by ops/aws/bot; mails the owner.
data "aws_sns_topic" "alarms" {
  name = var.alarm_topic
}

locals {
  account   = data.aws_caller_identity.me.account_id
  partition = data.aws_partition.current.partition
  name      = "tickr-labels-deadline"
  log_group = "/aws/lambda/${local.name}"
}

# --- Telegram secret ------------------------------------------------------------------------

# Only the two Telegram values, not the bot's tickr-bot/env (that one also holds the Webull keys,
# and its resource policy lets only the bot server read it). Created empty; the owner fills it
# from his Mac (README), so the value never enters Terraform state or this repository.
resource "aws_secretsmanager_secret" "telegram" {
  name        = "${local.name}/telegram"
  description = "Telegram alert credentials of the labels deadline Lambda, JSON: TICKR_TELEGRAM_BOT_TOKEN, TICKR_TELEGRAM_CHAT_ID. Filled by the owner; read only by the Lambda role."
}

data "aws_iam_policy_document" "telegram_secret" {
  statement {
    sid       = "OnlyTheLambdaReads"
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
      values   = [aws_iam_role.lambda.arn]
    }
  }
}

resource "aws_secretsmanager_secret_policy" "telegram" {
  secret_arn = aws_secretsmanager_secret.telegram.arn
  policy     = data.aws_iam_policy_document.telegram_secret.json
}

# --- Lambda ---------------------------------------------------------------------------------

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda" {
  name               = local.name
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

data "aws_iam_policy_document" "lambda" {
  # Only instances that carry the approval tag AND were launched from the labels template (EC2
  # tags every instance launched from a template with aws:ec2launchtemplate:id). The Lambda's
  # own filter narrows it further to one approval id. No subnet condition: tickr-labels-auto
  # names no subnet (the machine may start in any default subnet).
  statement {
    sid       = "TerminateApprovedLabelsMachines"
    actions   = ["ec2:TerminateInstances"]
    resources = ["arn:${local.partition}:ec2:${var.region}:${local.account}:instance/*"]
    condition {
      test     = "Null"
      variable = "aws:ResourceTag/${var.approval_tag_key}"
      values   = ["false"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/aws:ec2launchtemplate:id"
      values   = [data.aws_launch_template.labels.id]
    }
  }
  # AWS does not support resource-level scoping of DescribeInstances.
  statement {
    sid       = "FindInstances"
    actions   = ["ec2:DescribeInstances"]
    resources = ["*"]
  }
  statement {
    sid       = "ReadTelegramSecret"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.telegram.arn]
  }
  statement {
    sid       = "OwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.lambda.arn}:*"]
  }
}

resource "aws_iam_role_policy" "lambda" {
  name   = "labels-deadline"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda.json
}

resource "aws_cloudwatch_log_group" "lambda" {
  name              = local.log_group
  retention_in_days = var.log_retention_days
}

data "archive_file" "lambda" {
  type        = "zip"
  source_file = "${path.module}/lambda/deadline.py"
  output_path = "${path.module}/.build/deadline.zip"
}

resource "aws_lambda_function" "deadline" {
  function_name    = local.name
  description      = "Terminates every labels machine tagged with one approval id at its deadline and verifies it"
  role             = aws_iam_role.lambda.arn
  runtime          = "python3.12"
  handler          = "deadline.handler"
  filename         = data.archive_file.lambda.output_path
  source_code_hash = data.archive_file.lambda.output_base64sha256
  timeout          = var.lambda_timeout_seconds
  memory_size      = var.lambda_memory_mb

  environment {
    variables = {
      TAG_KEY              = var.approval_tag_key
      SECRET_ID            = aws_secretsmanager_secret.telegram.arn
      POLL_SECONDS         = tostring(var.poll_seconds)
      MARGIN_SECONDS       = tostring(var.margin_seconds)
      HTTP_TIMEOUT_SECONDS = tostring(var.http_timeout_seconds)
    }
  }

  depends_on = [aws_cloudwatch_log_group.lambda, aws_iam_role_policy.lambda]
}

resource "aws_lambda_function_event_invoke_config" "deadline" {
  function_name                = aws_lambda_function.deadline.function_name
  maximum_retry_attempts       = var.async_retries
  maximum_event_age_in_seconds = var.max_event_age_seconds
}

# Second channel: any failed invocation (a refusal, a timeout, a crash) mails the owner through
# the bot's alarm topic, even when Telegram is the thing that is broken.
resource "aws_cloudwatch_metric_alarm" "errors" {
  alarm_name          = "${local.name}-failed"
  alarm_description   = "Labels deadline Lambda failed: a labels machine may still be running. Check EC2 and the log group ${local.log_group}."
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = aws_lambda_function.deadline.function_name }
  statistic           = "Sum"
  period              = 60 # seconds: one bucket per minute
  evaluation_periods  = 1  # alarm on the first failed minute
  threshold           = 1  # one failed invocation
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [data.aws_sns_topic.alarms.arn]
}

# --- Scheduler ------------------------------------------------------------------------------

# The owner's one-time schedules live in this group, so the invoke role can trust exactly it.
resource "aws_scheduler_schedule_group" "deadline" {
  name = local.name
}

data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:${local.partition}:scheduler:${var.region}:${local.account}:schedule/${aws_scheduler_schedule_group.deadline.name}/*"]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name               = "${local.name}-scheduler"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
}

data "aws_iam_policy_document" "scheduler" {
  statement {
    sid       = "InvokeOnlyTheDeadline"
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_function.deadline.arn]
  }
}

resource "aws_iam_role_policy" "scheduler" {
  name   = "invoke-labels-deadline"
  role   = aws_iam_role.scheduler.id
  policy = data.aws_iam_policy_document.scheduler.json
}
