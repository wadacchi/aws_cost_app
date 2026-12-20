output "account_id" {
  description = "デプロイ先のアカウント ID"
  value       = data.aws_caller_identity.current.account_id
}

output "name_prefix" {
  description = "この環境のリソース名の接頭辞"
  value       = local.name_prefix
}
