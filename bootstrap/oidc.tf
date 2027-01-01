variable "github_sub_prefix" {
  type = string
}

locals {
  account = data.aws_caller_identity.current.account_id
  any     = "arn:aws:%s:ap-south-1:${local.account}:%s"
  state   = aws_s3_bucket.state.arn
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "trust" {
  for_each = {
    plan   = ["pull_request", "ref:refs/heads/main"]
    deploy = ["environment:production"]
  }

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [for s in each.value : "${var.github_sub_prefix}:${s}"]
    }
  }
}

resource "aws_iam_role" "gha" {
  for_each           = data.aws_iam_policy_document.trust
  name               = "pagesentry-gha-${each.key}"
  assume_role_policy = each.value.json
}

resource "aws_iam_role_policy_attachment" "read" {
  for_each   = aws_iam_role.gha
  role       = each.value.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy" "plan_lock" {
  name = "state-lock"
  role = aws_iam_role.gha["plan"].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:PutObject", "s3:DeleteObject"]
      Resource = "${local.state}/infra/*.tflock"
    }]
  })
}

resource "aws_iam_policy" "boundary" {
  name = "pagesentry-boundary"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = ["logs:*", "dynamodb:*", "s3:GetObject", "s3:PutObject", "sns:Publish", "lambda:InvokeFunction"]
      Resource = [
        format(local.any, "logs", "log-group:/aws/lambda/pagesentry-*"),
        format(local.any, "dynamodb", "table/pagesentry-*"),
        "arn:aws:s3:::pagesentry-site-*/*",
        format(local.any, "sns", "pagesentry-*"),
        format(local.any, "lambda", "function:pagesentry-*")
      ]
    }]
  })
}

resource "aws_iam_role_policy" "deploy" {
  name = "deploy"
  role = aws_iam_role.gha["deploy"].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = ["s3:*", "lambda:*", "dynamodb:*", "sns:*", "scheduler:*", "logs:*", "cloudwatch:*"]
        Resource = [
          "arn:aws:s3:::pagesentry-site-*",
          format(local.any, "lambda", "function:pagesentry-*"),
          format(local.any, "dynamodb", "table/pagesentry-*"),
          format(local.any, "sns", "pagesentry-*"),
          format(local.any, "scheduler", "schedule/default/pagesentry-*"),
          format(local.any, "logs", "log-group:/aws/lambda/pagesentry-*"),
          format(local.any, "cloudwatch", "alarm:pagesentry-*")
        ]
      },
      {
        Effect   = "Allow"
        Action   = "cloudfront:*"
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:DeleteObject"]
        Resource = "${local.state}/infra/*"
      },
      {
        Effect    = "Allow"
        Action    = ["iam:CreateRole", "iam:PutRolePolicy", "iam:AttachRolePolicy"]
        Resource  = "arn:aws:iam::${local.account}:role/pagesentry-app-*"
        Condition = { StringEquals = { "iam:PermissionsBoundary" = aws_iam_policy.boundary.arn } }
      },
      {
        Effect   = "Allow"
        Action   = ["iam:DeleteRole", "iam:DeleteRolePolicy", "iam:DetachRolePolicy", "iam:UpdateAssumeRolePolicy", "iam:TagRole", "iam:UntagRole", "iam:PassRole"]
        Resource = "arn:aws:iam::${local.account}:role/pagesentry-app-*"
      }
    ]
  })
}

output "role_arns" {
  value = { for k, r in aws_iam_role.gha : k => r.arn }
}
