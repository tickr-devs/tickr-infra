# --- tickr-auth enrollment records -------------------------------------------------------------
#
# The bot API is bound to tickr-auth once, from the owner's Mac (tickr-bot ops/auth-enroll.sh):
# it writes "installed", "reserved" and "consumed" records here, each create-only. They are the
# evidence that an enrollment grant was issued and used, kept outside both stores and their disk
# snapshots, so restoring either store cannot make a used grant look unused.
#
# Object Lock in compliance mode: no principal, account admins included, can delete or overwrite a
# record version until its retention ends (enrollment_record_keep_days). The bucket's retention is
# only a default, so the policy refuses a write or retention change that asks for governance mode
# or for fewer days than that. It also refuses any write without If-None-Match (a record never
# replaces another), every delete (no delete marker can hide a record), plain HTTP, and every
# access by the bot server's role (matched by ARN, so a recreated role stays refused).
#
# Monthly cost: a few records of under 1 KB and a handful of requests, below one cent.
# Irreversible part: once a record exists the bucket cannot be emptied or destroyed until that
# record's retention ends.

locals {
  enrollment_bucket = "tickr-auth-enrollment-${local.account}"
}

resource "aws_s3_bucket" "enrollment" {
  bucket              = local.enrollment_bucket
  object_lock_enabled = true
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "enrollment" {
  bucket = aws_s3_bucket.enrollment.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_object_lock_configuration" "enrollment" {
  bucket = aws_s3_bucket.enrollment.id
  rule {
    default_retention {
      mode = "COMPLIANCE"
      days = var.enrollment_record_keep_days
    }
  }
  depends_on = [aws_s3_bucket_versioning.enrollment]
}

resource "aws_s3_bucket_public_access_block" "enrollment" {
  bucket                  = aws_s3_bucket.enrollment.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "enrollment" {
  bucket = aws_s3_bucket.enrollment.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "enrollment" {
  bucket = aws_s3_bucket.enrollment.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

data "aws_iam_policy_document" "enrollment" {
  statement {
    sid       = "CreateOnly"
    effect    = "Deny"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.enrollment.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Null"
      variable = "s3:if-none-match"
      values   = ["true"]
    }
  }
  statement {
    # StringEquals is false when the header is absent, so a write that sends no mode takes the
    # compliance default; a NotEquals or IfExists form would refuse every normal write.
    sid       = "NoGovernanceMode"
    effect    = "Deny"
    actions   = ["s3:PutObject", "s3:PutObjectRetention"]
    resources = ["${aws_s3_bucket.enrollment.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "StringEquals"
      variable = "s3:object-lock-mode"
      values   = ["GOVERNANCE"]
    }
  }
  statement {
    # NumericLessThan is false when the key is absent (no retention sent: the default applies).
    sid       = "NoShortRetention"
    effect    = "Deny"
    actions   = ["s3:PutObject", "s3:PutObjectRetention"]
    resources = ["${aws_s3_bucket.enrollment.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "NumericLessThan"
      variable = "s3:object-lock-remaining-retention-days"
      values   = [tostring(var.enrollment_record_keep_days)]
    }
  }
  statement {
    sid       = "NoDeletes"
    effect    = "Deny"
    actions   = ["s3:DeleteObject", "s3:DeleteObjectVersion", "s3:PutLifecycleConfiguration"]
    resources = [aws_s3_bucket.enrollment.arn, "${aws_s3_bucket.enrollment.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }
  statement {
    sid       = "NotFromTheServer"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.enrollment.arn, "${aws_s3_bucket.enrollment.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:PrincipalArn"
      values   = [aws_iam_role.bot.arn]
    }
  }
  statement {
    sid       = "TlsOnly"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.enrollment.arn, "${aws_s3_bucket.enrollment.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "enrollment" {
  bucket     = aws_s3_bucket.enrollment.id
  policy     = data.aws_iam_policy_document.enrollment.json
  depends_on = [aws_s3_bucket_public_access_block.enrollment]
}
