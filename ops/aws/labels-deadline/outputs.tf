output "lambda_arn" {
  description = "The deadline Lambda; the --target Arn of every deadline schedule."
  value       = aws_lambda_function.deadline.arn
}

output "scheduler_role_arn" {
  description = "Role EventBridge Scheduler invokes the Lambda with (may invoke only it, only from the schedule group); the --target RoleArn."
  value       = aws_iam_role.scheduler.arn
}

output "schedule_group" {
  description = "Schedule group every deadline schedule goes into (the scheduler role trusts only this group)."
  value       = aws_scheduler_schedule_group.deadline.name
}

output "telegram_secret" {
  description = "Empty secret the owner fills with TICKR_TELEGRAM_BOT_TOKEN and TICKR_TELEGRAM_CHAT_ID (README); only the Lambda role reads it."
  value       = aws_secretsmanager_secret.telegram.name
}

locals {
  schedule_input = jsonencode({ approval_id = "<APPROVAL_ID>", tag_key = var.approval_tag_key })
  schedule_target = jsonencode({
    Arn         = aws_lambda_function.deadline.arn
    RoleArn     = aws_iam_role.scheduler.arn
    Input       = local.schedule_input
    RetryPolicy = { MaximumRetryAttempts = var.scheduler_retry_attempts }
  })
}

output "schedule_interface" {
  description = "How to arm one deadline: schedule name, group, Input JSON and the create-schedule command, with <APPROVAL_ID> (letters, digits, . _ - only) and <T_EXT_UTC> (YYYY-MM-DDThh:mm:ss, UTC) to fill in."
  value = {
    schedule_name = "labels-<APPROVAL_ID>"
    group         = aws_scheduler_schedule_group.deadline.name
    input         = local.schedule_input
    command = join(" ", [
      "aws scheduler create-schedule --region ${var.region}",
      "--name labels-<APPROVAL_ID> --group-name ${aws_scheduler_schedule_group.deadline.name}",
      "--schedule-expression 'at(<T_EXT_UTC>)' --schedule-expression-timezone UTC",
      "--flexible-time-window Mode=OFF --action-after-completion DELETE",
      "--target '${local.schedule_target}'",
    ])
  }
}
