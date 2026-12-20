data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

data "aws_route53_zone" "env" {
  for_each = var.environments

  name         = each.value.hosted_zone_name
  private_zone = false
}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition

  # GitHub の immutable subject 形式。名前の後ろに数値 ID が付く（リポジトリの改名・再作成で別物と取り違えない）
  github_sub_prefix = "repo:${var.github_owner}@${var.github_owner_id}/${var.github_repo}@${var.github_repo_id}"

  # CloudFront 用の ACM / WAF は us-east-1。IAM / Route 53 / CloudFront などのグローバルサービスも us-east-1 として評価される
  allowed_regions = distinct([var.region, "us-east-1"])

  state_bucket_name = "${var.project}-tfstate-${local.account_id}"

  # bootstrap が作るロール。apply ロールからは変更させない
  bootstrap_role_prefix = "${var.project}-gha-"
}
