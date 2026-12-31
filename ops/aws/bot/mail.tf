# --- tickr-auth's mail (README, "tickr-auth's mail") ------------------------------------------

# Who sends tickr-auth's mail (password reset, account recovery): a user of its own that can only
# send, only from one address and only from this server, since tickr-auth's account is kept from
# the server role. Its access key is made by the owner and goes straight into the secret
# below (README): Terraform would keep it in its state. SES itself checks the From domain, which
# ops/aws/web verified.
resource "aws_iam_user" "auth_mail" {
  count = local.first ? 1 : 0
  name  = "tickr-auth-mail"
}

data "aws_iam_policy_document" "auth_mail" {
  statement {
    sid       = "SendFromOneAddress"
    actions   = ["ses:SendEmail"]
    resources = ["arn:${local.partition}:ses:${var.region}:${local.account}:identity/${split("@", var.auth_mail_from)[1]}"]
    condition {
      test     = "StringEquals"
      variable = "ses:FromAddress"
      values   = [var.auth_mail_from]
    }
    # A copied key is worth nothing elsewhere.
    condition {
      test     = "IpAddress"
      variable = "aws:SourceIp"
      values   = ["${aws_eip.bot.public_ip}/32"]
    }
  }
}

resource "aws_iam_user_policy" "auth_mail" {
  count  = local.first ? 1 : 0
  name   = "send-mail"
  user   = aws_iam_user.auth_mail[0].name
  policy = data.aws_iam_policy_document.auth_mail.json
}

# That key, as one JSON object {"NAME": "value"}, merged into /run/tickr-auth/env by tickr-secrets
# once it has a value. Nothing else belongs here: replacing the key replaces the whole value.
# Apart from tickr-auth/env because nobody but the server can read that one back to add a name to
# it. Same read policy.
resource "aws_secretsmanager_secret" "auth_mail" {
  count       = local.first ? 1 : 0
  name        = "tickr-auth/mail"
  description = "tickr-auth's mail credential variables, JSON object of NAME to value; read only by the bot server role"
}

resource "aws_secretsmanager_secret_policy" "auth_mail" {
  count      = local.first ? 1 : 0
  secret_arn = aws_secretsmanager_secret.auth_mail[0].arn
  policy     = data.aws_iam_policy_document.bot_env.json
}
