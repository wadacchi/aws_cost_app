locals {
  oidc_sub_plan = "repo:${local.github_repo_full}:pull_request"

  # GitHub Environments の名前。infra の apply とアプリのデプロイで分ける
  oidc_sub_apply  = { for env, _ in var.environments : env => "repo:${local.github_repo_full}:environment:${env}-infra" }
  oidc_sub_deploy = { for env, _ in var.environments : env => "repo:${local.github_repo_full}:environment:${env}" }

  workload_role_arn_prefix   = { for env, _ in var.environments : env => "arn:${local.partition}:iam::${local.account_id}:role/${var.project}-${env}-" }
  workload_policy_arn_prefix = { for env, _ in var.environments : env => "arn:${local.partition}:iam::${local.account_id}:policy/${var.project}-${env}-" }
}

data "aws_iam_policy_document" "trust_plan" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [local.oidc_sub_plan]
    }
  }
}

data "aws_iam_policy_document" "trust_apply" {
  for_each = var.environments

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [local.oidc_sub_apply[each.key]]
    }
  }
}

data "aws_iam_policy_document" "trust_deploy" {
  for_each = var.environments

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [local.oidc_sub_deploy[each.key]]
    }
  }
}

# ---------------------------------------------------------------------------
# state バケットへのアクセス（全ロール共通）
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "state_read_lock" {
  statement {
    sid       = "ListStateBucket"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.tfstate.arn]
  }

  statement {
    sid       = "ReadState"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/*"]
  }

  statement {
    sid       = "ManageLockFile"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/*.tflock"]
  }
}

data "aws_iam_policy_document" "state_write" {
  for_each = var.environments

  source_policy_documents = [data.aws_iam_policy_document.state_read_lock.json]

  statement {
    sid       = "WriteEnvState"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/${each.key}/*"]
  }
}

# ---------------------------------------------------------------------------
# plan ロール（PR 用・全環境共通・読み取りのみ）
# ---------------------------------------------------------------------------

resource "aws_iam_role" "plan" {
  name                 = "${local.bootstrap_role_prefix}plan"
  description          = "GitHub Actions: terraform plan on pull requests"
  assume_role_policy   = data.aws_iam_policy_document.trust_plan.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "plan_readonly" {
  role       = aws_iam_role.plan.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy" "plan_state" {
  name   = "tfstate"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.state_read_lock.json
}

# ---------------------------------------------------------------------------
# apply ロール（環境ごと）
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "apply_services" {
  for_each = var.environments

  statement {
    sid    = "ManageProjectServices"
    effect = "Allow"
    actions = [
      "acm:*",
      "application-autoscaling:*",
      "budgets:*",
      "cloudfront:*",
      "cloudwatch:*",
      "cognito-idp:*",
      "ec2:*",
      "ecr:*",
      "ecs:*",
      "elasticloadbalancing:*",
      "events:*",
      "kms:*",
      "logs:*",
      "rds:*",
      "s3:*",
      "scheduler:*",
      "secretsmanager:*",
      "sns:*",
      "ssm:GetParameter",
      "ssm:GetParameters",
      "sts:GetCallerIdentity",
      "tag:GetResources",
      "wafv2:*",
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = local.allowed_regions
    }
  }

  statement {
    sid    = "Route53Read"
    effect = "Allow"
    actions = [
      "route53:Get*",
      "route53:List*",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "Route53WriteEnvZone"
    effect    = "Allow"
    actions   = ["route53:ChangeResourceRecordSets", "route53:ChangeTagsForResource"]
    resources = [data.aws_route53_zone.env[each.key].arn]
  }

  statement {
    sid    = "ProtectStateBucket"
    effect = "Deny"
    actions = [
      "s3:DeleteBucket",
      "s3:DeleteBucketPolicy",
      "s3:PutBucketPolicy",
      "s3:PutBucketVersioning",
      "s3:PutLifecycleConfiguration",
      "s3:PutEncryptionConfiguration",
      "s3:PutBucketPublicAccessBlock",
    ]
    resources = [aws_s3_bucket.tfstate.arn]
  }

  statement {
    sid     = "ProtectOtherState"
    effect  = "Deny"
    actions = ["s3:PutObject", "s3:DeleteObject", "s3:DeleteObjectVersion"]
    resources = concat(
      ["${aws_s3_bucket.tfstate.arn}/bootstrap/*"],
      [for env, _ in var.environments : "${aws_s3_bucket.tfstate.arn}/${env}/*" if env != each.key],
    )
  }
}

data "aws_iam_policy_document" "apply_iam" {
  for_each = var.environments

  statement {
    sid       = "IamRead"
    effect    = "Allow"
    actions   = ["iam:Get*", "iam:List*"]
    resources = ["*"]
  }

  statement {
    sid    = "CreateRolesWithBoundary"
    effect = "Allow"
    actions = [
      "iam:CreateRole",
      "iam:PutRolePolicy",
      "iam:AttachRolePolicy",
      "iam:PutRolePermissionsBoundary",
    ]
    resources = ["${local.workload_role_arn_prefix[each.key]}*"]

    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [aws_iam_policy.workload_boundary.arn]
    }
  }

  statement {
    sid    = "ManageEnvRoles"
    effect = "Allow"
    actions = [
      "iam:DeleteRole",
      "iam:DeleteRolePolicy",
      "iam:DetachRolePolicy",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:UpdateRole",
      "iam:UpdateRoleDescription",
      "iam:UpdateAssumeRolePolicy",
    ]
    resources = ["${local.workload_role_arn_prefix[each.key]}*"]
  }

  statement {
    sid    = "ManageEnvPolicies"
    effect = "Allow"
    actions = [
      "iam:CreatePolicy",
      "iam:CreatePolicyVersion",
      "iam:DeletePolicy",
      "iam:DeletePolicyVersion",
      "iam:TagPolicy",
      "iam:UntagPolicy",
    ]
    resources = ["${local.workload_policy_arn_prefix[each.key]}*"]
  }

  statement {
    sid       = "PassEnvRoles"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["${local.workload_role_arn_prefix[each.key]}*"]
  }

  statement {
    sid       = "CreateServiceLinkedRoles"
    effect    = "Allow"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values = [
        "ecs.amazonaws.com",
        "ecs.application-autoscaling.amazonaws.com",
        "elasticloadbalancing.amazonaws.com",
        "rds.amazonaws.com",
        "vpcorigin.cloudfront.amazonaws.com",
      ]
    }
  }

  statement {
    sid    = "DenyBoundaryRemoval"
    effect = "Deny"
    actions = [
      "iam:DeleteRolePermissionsBoundary",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "DenyBootstrapChanges"
    effect = "Deny"
    actions = [
      "iam:Create*",
      "iam:Delete*",
      "iam:Put*",
      "iam:Attach*",
      "iam:Detach*",
      "iam:Update*",
      "iam:SetDefaultPolicyVersion",
      "iam:Tag*",
      "iam:Untag*",
    ]
    resources = [
      "arn:${local.partition}:iam::${local.account_id}:role/${local.bootstrap_role_prefix}*",
      aws_iam_policy.workload_boundary.arn,
      data.aws_iam_openid_connect_provider.github.arn,
    ]
  }
}

resource "aws_iam_policy" "apply_services" {
  for_each = var.environments

  name   = "${local.bootstrap_role_prefix}apply-${each.key}-services"
  policy = data.aws_iam_policy_document.apply_services[each.key].json
}

resource "aws_iam_policy" "apply_iam" {
  for_each = var.environments

  name   = "${local.bootstrap_role_prefix}apply-${each.key}-iam"
  policy = data.aws_iam_policy_document.apply_iam[each.key].json
}

resource "aws_iam_role" "apply" {
  for_each = var.environments

  name                 = "${local.bootstrap_role_prefix}apply-${each.key}"
  description          = "GitHub Actions: terraform apply for ${each.key}"
  assume_role_policy   = data.aws_iam_policy_document.trust_apply[each.key].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "apply_services" {
  for_each = var.environments

  role       = aws_iam_role.apply[each.key].name
  policy_arn = aws_iam_policy.apply_services[each.key].arn
}

resource "aws_iam_role_policy_attachment" "apply_iam" {
  for_each = var.environments

  role       = aws_iam_role.apply[each.key].name
  policy_arn = aws_iam_policy.apply_iam[each.key].arn
}

resource "aws_iam_role_policy" "apply_state" {
  for_each = var.environments

  name   = "tfstate"
  role   = aws_iam_role.apply[each.key].id
  policy = data.aws_iam_policy_document.state_write[each.key].json
}

# ---------------------------------------------------------------------------
# deploy ロール（環境ごと・アプリのデプロイのみ）
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "deploy" {
  for_each = var.environments

  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "EcrPush"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = ["arn:${local.partition}:ecr:${var.region}:${local.account_id}:repository/${var.project}-${each.key}-*"]
  }

  statement {
    sid = "EcsDeploy"
    actions = [
      "ecs:DescribeServices",
      "ecs:DescribeTaskDefinition",
      "ecs:DescribeTasks",
      "ecs:ListTasks",
      "ecs:RegisterTaskDefinition",
      "ecs:RunTask",
      "ecs:TagResource",
      "ecs:UpdateService",
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }

  statement {
    sid       = "PassTaskRoles"
    actions   = ["iam:PassRole"]
    resources = ["${local.workload_role_arn_prefix[each.key]}*"]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }

  statement {
    sid = "ReadTaskLogs"
    actions = [
      "logs:FilterLogEvents",
      "logs:GetLogEvents",
    ]
    resources = ["arn:${local.partition}:logs:${var.region}:${local.account_id}:log-group:/ecs/${var.project}-${each.key}*"]
  }

  statement {
    sid       = "FrontendBucketList"
    actions   = ["s3:ListBucket"]
    resources = ["arn:${local.partition}:s3:::${var.project}-${each.key}-frontend-*"]
  }

  statement {
    sid       = "FrontendBucketWrite"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["arn:${local.partition}:s3:::${var.project}-${each.key}-frontend-*/*"]
  }

  statement {
    sid = "CloudFrontInvalidation"
    actions = [
      "cloudfront:CreateInvalidation",
      "cloudfront:GetInvalidation",
      "cloudfront:ListDistributions",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role" "deploy" {
  for_each = var.environments

  name                 = "${local.bootstrap_role_prefix}deploy-${each.key}"
  description          = "GitHub Actions: application deploy for ${each.key}"
  assume_role_policy   = data.aws_iam_policy_document.trust_deploy[each.key].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "deploy" {
  for_each = var.environments

  name   = "deploy"
  role   = aws_iam_role.deploy[each.key].id
  policy = data.aws_iam_policy_document.deploy[each.key].json
}
