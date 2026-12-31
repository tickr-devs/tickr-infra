# The first server (workspace default) keeps the names it was created with: a changed one would
# replace a running resource. No AWS account is read (mock providers).

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_subnets" {
    defaults = { ids = ["subnet-1"] }
  }
}

mock_provider "archive" {}

variables {
  alert_email = "owner@example.com"
}

run "the_first_server_keeps_its_names" {
  command = plan

  assert {
    condition = [
      aws_secretsmanager_secret.bot_env.name, aws_secretsmanager_secret.bot_apns.name,
      aws_secretsmanager_secret.bot_massive.name, aws_secretsmanager_secret.auth_env[0].name,
      aws_secretsmanager_secret.auth_mail[0].name,
      aws_secretsmanager_secret.keys_env.name, aws_secretsmanager_secret.offsite_telegram.name,
      aws_iam_role.bot.name, aws_iam_instance_profile.bot.name, aws_security_group.bot.name,
      aws_iam_role.offsite.name, aws_lambda_function.offsite.function_name,
      aws_s3_bucket.offsite.bucket, aws_sns_topic.alarms.name, aws_ebs_volume.data.tags["Name"],
      ] == [
      "tickr-bot/env", "tickr-bot/apns",
      "tickr-bot/massive", "tickr-auth/env",
      "tickr-auth/mail",
      "tickr-keys/env", "tickr-bot/offsite-telegram",
      "tickr-bot-server", "tickr-bot-server", "tickr-bot",
      "tickr-bot-offsite-alarm", "tickr-bot-offsite-alarm",
      "tickr-bot-offsite-123456789012", "tickr-bot-alarms", "tickr-bot-data",
    ]
    error_message = "A name of the first server changed."
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.heartbeat.namespace == "Tickr/Bot" && aws_cloudwatch_metric_alarm.auth_guard[0].namespace == "Tickr/Bot"
    error_message = "The first server's metric namespace changed: its alarms would see no data."
  }

  assert {
    condition     = aws_iam_user.auth_mail[0].name == "tickr-auth-mail" && data.aws_iam_policy_document.auth_mail.statement[0].actions == toset(["ses:SendEmail"])
    error_message = "tickr-auth's mail user is renamed or may do more than send."
  }

  assert {
    condition = (
      length(data.aws_iam_policy_document.auth_mail.statement) == 1 &&
      data.aws_iam_policy_document.auth_mail.statement[0].resources == toset(["arn:aws:ses:us-east-1:123456789012:identity/tickr.bot"]) &&
      # By variable (two on one variable fail here), without the address, which only an apply knows.
      { for c in data.aws_iam_policy_document.auth_mail.statement[0].condition : c.variable => c.test } ==
      { "ses:FromAddress" = "StringEquals", "aws:SourceIp" = "IpAddress" } &&
      { for c in data.aws_iam_policy_document.auth_mail.statement[0].condition : c.variable => c.values }["ses:FromAddress"] == tolist([var.auth_mail_from])
    )
    error_message = "tickr-auth's mail key may send from another address, domain or server."
  }

  assert {
    condition     = length(aws_ecr_repository.bot) == 1 && length(aws_dlm_lifecycle_policy.data) == 1 && length(aws_ebs_volume.auth) == 1
    error_message = "The first server owns the registry, the snapshot rule and tickr-auth's disk."
  }

  assert {
    condition = length([for s in data.aws_iam_policy_document.bot_pull.statement :
    s if contains(s.actions, "ecr:PutImage")]) == 1
    error_message = "The first server cannot mark a release, so no server can be given a new one."
  }
}

run "the_first_server_keeps_its_domain" {
  command = plan

  variables {
    bot_domain = "other.tickr.bot"
  }

  expect_failures = [aws_instance.bot]
}
