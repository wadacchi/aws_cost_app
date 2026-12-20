output "vpc_id" {
  description = "VPC ID"
  value       = aws_vpc.this.id
}

output "vpc_cidr" {
  description = "VPC の CIDR"
  value       = aws_vpc.this.cidr_block
}

output "public_subnet_ids" {
  description = "Public Subnet の ID（azs の順）"
  value       = [for az in var.azs : aws_subnet.public[az].id]
}

output "private_subnet_ids" {
  description = "Private Subnet の ID（azs の順）"
  value       = [for az in var.azs : aws_subnet.private[az].id]
}

output "public_route_table_id" {
  description = "Public Subnet のルートテーブル ID"
  value       = aws_route_table.public.id
}

output "private_route_table_id" {
  description = "Private Subnet のルートテーブル ID"
  value       = aws_route_table.private.id
}

output "s3_endpoint_prefix_list_id" {
  description = "S3 Gateway Endpoint のプレフィックスリスト ID（SG の送信ルールで使う）"
  value       = aws_vpc_endpoint.s3.prefix_list_id
}

output "nat_gateway_enabled" {
  description = "NAT Gateway の有無。ECS をどちらのサブネットに置くかの判断に使う"
  value       = var.enable_nat_gateway
}
