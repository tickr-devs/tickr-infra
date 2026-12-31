# What only the first server owns has a count, so its address in the first server's state gained an
# index. These keep the running resources: without a change to any of them, a plan shows moves only.
moved {
  from = aws_secretsmanager_secret.auth_env
  to   = aws_secretsmanager_secret.auth_env[0]
}

moved {
  from = aws_secretsmanager_secret_policy.auth_env
  to   = aws_secretsmanager_secret_policy.auth_env[0]
}

moved {
  from = aws_ebs_volume.auth
  to   = aws_ebs_volume.auth[0]
}

moved {
  from = aws_volume_attachment.auth
  to   = aws_volume_attachment.auth[0]
}

moved {
  from = aws_iam_role.dlm
  to   = aws_iam_role.dlm[0]
}

moved {
  from = aws_iam_role_policy_attachment.dlm
  to   = aws_iam_role_policy_attachment.dlm[0]
}

moved {
  from = aws_dlm_lifecycle_policy.data
  to   = aws_dlm_lifecycle_policy.data[0]
}

moved {
  from = aws_cloudwatch_metric_alarm.auth_guard
  to   = aws_cloudwatch_metric_alarm.auth_guard[0]
}

moved {
  from = aws_ecr_repository.bot
  to   = aws_ecr_repository.bot[0]
}

moved {
  from = aws_ecr_lifecycle_policy.bot
  to   = aws_ecr_lifecycle_policy.bot[0]
}

moved {
  from = aws_iam_openid_connect_provider.github
  to   = aws_iam_openid_connect_provider.github[0]
}

moved {
  from = aws_iam_role.image_push
  to   = aws_iam_role.image_push[0]
}

moved {
  from = aws_iam_role_policy.image_push
  to   = aws_iam_role_policy.image_push[0]
}
