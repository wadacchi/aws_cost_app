output "state_bucket" {
  description = "Terraform state 用 S3 バケット"
  value       = aws_s3_bucket.tfstate.bucket
}

output "backend_config" {
  description = "envs/<env>/backend.tf に書く設定"
  value = { for env, _ in var.environments : env => {
    bucket       = aws_s3_bucket.tfstate.bucket
    key          = "${env}/terraform.tfstate"
    region       = var.region
    encrypt      = true
    use_lockfile = true
  } }
}

output "workload_boundary_arn" {
  description = "ワークロード用ロールに必ず付けるパーミッションバウンダリ"
  value       = aws_iam_policy.workload_boundary.arn
}

output "workload_role_name_prefix" {
  description = "apply ロールが作成できるロール名の接頭辞"
  value       = { for env, _ in var.environments : env => "${var.project}-${env}-" }
}

output "github_plan_role_arn" {
  description = "GitHub Secrets / Variables: AWS_PLAN_ROLE_ARN（PR 用）"
  value       = aws_iam_role.plan.arn
}

output "github_apply_role_arns" {
  description = "GitHub Environment <env>-infra の AWS_ROLE_ARN"
  value       = { for env, role in aws_iam_role.apply : env => role.arn }
}

output "github_deploy_role_arns" {
  description = "GitHub Environment <env> の AWS_ROLE_ARN"
  value       = { for env, role in aws_iam_role.deploy : env => role.arn }
}
