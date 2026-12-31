# Release image: built by CI from a commit on main (.github/workflows/server-image.yml), tagged
# with that commit, pushed here, pulled by the server. Tags are immutable, so a tag always means
# the code of its commit, which the bot also records (TICKR_CODE_VERSION).

# Every server runs the same image: the first server's stack owns the registry, the others read it.
data "aws_ecr_repository" "shared" {
  count = local.first ? 0 : 1
  name  = "tickr-bot"
}

locals {
  image_repository = {
    arn = one(concat(aws_ecr_repository.bot[*].arn, data.aws_ecr_repository.shared[*].arn))
    url = one(concat(aws_ecr_repository.bot[*].repository_url, data.aws_ecr_repository.shared[*].repository_url))
  }
}

resource "aws_ecr_repository" "bot" {
  count                = local.first ? 1 : 0
  name                 = "tickr-bot"
  image_tag_mutability = "IMMUTABLE"
  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_lifecycle_policy" "bot" {
  count      = local.first ? 1 : 0
  repository = aws_ecr_repository.bot[0].name
  policy = jsonencode({
    # An image matched by a rule is never expired by a lower-priority one, so deployed releases
    # (tag release-<commit>, added by tickr-image-pull) only ever count against releases_kept.
    rules = [{
      rulePriority = 1
      description  = "deployed releases: keep the newest"
      selection = {
        tagStatus      = "tagged"
        tagPatternList = ["release-*"]
        countType      = "imageCountMoreThan"
        countNumber    = var.releases_kept
      }
      action = { type = "expire" }
      }, {
      rulePriority = 2
      description  = "other images: keep the newest"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = var.images_kept
      }
      action = { type = "expire" }
    }]
  })
}

# GitHub Actions signs in with a short-lived OIDC token: no AWS key is stored in GitHub.
resource "aws_iam_openid_connect_provider" "github" {
  count          = local.first ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
  # Required by the provider; AWS checks GitHub's certificate against its own trusted CAs and no
  # longer uses these for this host. GitHub's two published intermediate thumbprints.
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1", "1c58a3a8518e8759bf075b76b750d4f2df264fcd"]
}

data "aws_iam_policy_document" "image_push_assume" {
  count = local.first ? 1 : 0
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github[0].arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # Only a workflow run on main of this one repository; never a pull request or a fork.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repo}:ref:refs/heads/main"]
    }
  }
}

resource "aws_iam_role" "image_push" {
  count                = local.first ? 1 : 0
  name                 = "tickr-image-push"
  assume_role_policy   = data.aws_iam_policy_document.image_push_assume[0].json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "image_push" {
  count = local.first ? 1 : 0
  statement {
    sid       = "Login"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid = "PushBotImage"
    actions = [
      "ecr:BatchCheckLayerAvailability", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload", "ecr:PutImage", "ecr:BatchGetImage", "ecr:DescribeImages",
    ]
    resources = [local.image_repository.arn]
  }
}

resource "aws_iam_role_policy" "image_push" {
  count  = local.first ? 1 : 0
  name   = "push-bot-image"
  role   = aws_iam_role.image_push[0].id
  policy = data.aws_iam_policy_document.image_push[0].json
}

# The server pulls the image and may add any new tag to content already in the registry (PutImage;
# ECR has no condition key for the tag): tickr-image-pull marks a release with it. It cannot upload
# layers or delete an image, and tags are immutable, so no existing tag can be moved.
# A further server only pulls: one user's server must not add tags to the registry every server is
# deployed from.
data "aws_iam_policy_document" "bot_pull" {
  statement {
    sid       = "Login"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid       = "PullBotImage"
    actions   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability", "ecr:DescribeImages"]
    resources = [local.image_repository.arn]
  }
  dynamic "statement" {
    for_each = local.first ? [local.image_repository.arn] : []
    content {
      sid       = "MarkRelease"
      actions   = ["ecr:PutImage"]
      resources = [statement.value]
    }
  }
}

resource "aws_iam_role_policy" "bot_pull" {
  name   = "pull-bot-image"
  role   = aws_iam_role.bot.id
  policy = data.aws_iam_policy_document.bot_pull.json
}
