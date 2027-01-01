output "server_address" {
  description = "Elastic IP of the bot server: the A record of the bot's domain at Namecheap, and the address to bind a Webull key to."
  value       = aws_eip.bot.public_ip
}

output "instance_id" {
  description = "Server instance id, for `aws ssm start-session --target`."
  value       = aws_instance.bot.id
}

output "bot_secret" {
  description = "Secrets Manager secret for the bot's credential variables: the owner fills the first server's, a further server's stays empty (README)."
  value       = aws_secretsmanager_secret.bot_env.name
}

output "apns_secret" {
  description = "Secrets Manager secret the owner fills with the Apple push key variables (README)."
  value       = aws_secretsmanager_secret.bot_apns.name
}

output "massive_secret" {
  description = "Secrets Manager secret the owner fills with the Massive key variable (README)."
  value       = aws_secretsmanager_secret.bot_massive.name
}

output "offsite_telegram_secret" {
  description = "Secrets Manager secret the owner fills with the off-server alarm's Telegram variables (README, Off-server alarm)."
  value       = aws_secretsmanager_secret.offsite_telegram.name
}

output "image_repository" {
  description = "Registry the server pulls the release image from (tag = commit)."
  value       = local.image_repository.url
}

output "image_push_role" {
  description = "Role the image workflow assumes; set it as the repository variable AWS_IMAGE_PUSH_ROLE (README). Null on a further server."
  value       = one(aws_iam_role.image_push[*].arn)
}

output "service_uid" {
  description = "uid of the server's tickr account (variable service_uid): the README's metadata-block step writes it into /srv/tickr/etc/uid.env."
  value       = var.service_uid
}

output "data_volume_id" {
  description = "Id of the data disk (aws_ebs_volume.data), checked after a move of the data folder (README)."
  value       = aws_ebs_volume.data.id
}

output "auth_secret" {
  description = "Secrets Manager secret the owner fills with tickr-auth's credential variables (README, tickr-auth). Null on a further server, which has no tickr-auth."
  value       = one(aws_secretsmanager_secret.auth_env[*].name)
}

output "auth_volume_id" {
  description = "Id of tickr-auth's data disk (aws_ebs_volume.auth), mounted at /srv/tickr/auth/data. Null on a further server."
  value       = one(aws_ebs_volume.auth[*].id)
}

output "auth_uid" {
  description = "uid of the server's tickr-auth account (variable auth_uid), passed to tickr-auth-setup (README, tickr-auth)."
  value       = var.auth_uid
}

output "keys_uid" {
  description = "uid of the credentials worker's account, for files/tickr-keys-setup."
  value       = var.keys_uid
}

output "feed_uid" {
  description = "uid of the shared market feed's account, for feed/tickr-feed-setup."
  value       = var.feed_uid
}

output "feed_port" {
  description = "The shared market feed's loopback port, for feed/tickr-feed-setup."
  value       = var.feed_port
}

output "auth_port" {
  description = "tickr-auth's loopback port (variable auth_port), passed to tickr-auth-setup."
  value       = var.auth_port
}

output "auth_revoke_port" {
  description = "The trading API's revoke port (variable auth_revoke_port), passed to tickr-auth-setup."
  value       = var.auth_revoke_port
}
