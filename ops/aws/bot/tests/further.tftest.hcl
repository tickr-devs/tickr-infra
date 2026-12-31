# A further server (any workspace but default; run with TF_WORKSPACE=second) shares no name with
# the first one and creates nothing the first one owns. No AWS account is read (mock providers).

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
  bot_domain  = "second.tickr.bot"
}

run "a_further_server_has_names_of_its_own" {
  command = plan

  assert {
    condition = alltrue([for name in [
      aws_secretsmanager_secret.bot_env.name, aws_secretsmanager_secret.bot_apns.name,
      aws_secretsmanager_secret.bot_massive.name, aws_secretsmanager_secret.keys_env.name,
      aws_secretsmanager_secret.offsite_telegram.name, aws_iam_role.bot.name,
      aws_iam_instance_profile.bot.name, aws_security_group.bot.name, aws_iam_role.offsite.name,
      aws_lambda_function.offsite.function_name, aws_cloudwatch_log_group.offsite.name,
      aws_s3_bucket.offsite.bucket, aws_sns_topic.alarms.name, aws_ebs_volume.data.tags["Name"],
      aws_eip.bot.tags["Name"], aws_instance.bot.tags["Name"],
      aws_cloudwatch_metric_alarm.system_check.alarm_name,
      aws_cloudwatch_metric_alarm.instance_check.alarm_name,
      aws_cloudwatch_metric_alarm.cpu_surplus_charged.alarm_name,
      aws_cloudwatch_metric_alarm.heartbeat.alarm_name,
    ] : can(regex("^(/aws/lambda/)?tickr-(bot|keys)-second", name))])
    error_message = "A name of the further server is not its own."
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.heartbeat.namespace == "Tickr/Bot-second"
    error_message = "With the first server's namespace, one living server would hide the other's silence."
  }

  assert {
    condition = length(concat(aws_ecr_repository.bot, aws_ecr_lifecycle_policy.bot,
      aws_iam_openid_connect_provider.github, aws_iam_role.image_push, aws_dlm_lifecycle_policy.data,
      aws_iam_role.dlm, aws_ebs_volume.auth, aws_secretsmanager_secret.auth_env, aws_iam_user.auth_mail,
    aws_secretsmanager_secret.auth_mail)) == 0
    error_message = "A further server creates something the first one owns."
  }

  assert {
    condition = alltrue([for s in data.aws_iam_policy_document.bot_pull.statement :
    !contains(s.actions, "ecr:PutImage")])
    error_message = "A further server may add tags to the registry every server is deployed from."
  }
}

run "a_further_server_cannot_take_the_first_domain" {
  command = plan

  variables {
    bot_domain = "api.tickr.bot"
  }

  expect_failures = [aws_instance.bot]
}
