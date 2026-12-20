output "account_id" {
  description = "デプロイ先のアカウント ID"
  value       = data.aws_caller_identity.current.account_id
}

output "name_prefix" {
  description = "この環境のリソース名の接頭辞"
  value       = local.name_prefix
}

output "vpc_id" {
  description = "VPC ID"
  value       = module.network.vpc_id
}

output "public_subnet_ids" {
  description = "Public Subnet の ID"
  value       = module.network.public_subnet_ids
}

output "private_subnet_ids" {
  description = "Private Subnet の ID"
  value       = module.network.private_subnet_ids
}
