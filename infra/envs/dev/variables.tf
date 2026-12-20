variable "project" {
  description = "リソース名の接頭辞"
  type        = string
  default     = "aws-cost-analyzer"
}

variable "environment" {
  description = "環境名"
  type        = string
}

variable "region" {
  description = "メインのリージョン"
  type        = string
  default     = "ap-northeast-1"
}

variable "vpc_cidr" {
  description = "VPC の CIDR"
  type        = string
}

variable "azs" {
  description = "使用する AZ"
  type        = list(string)
}

variable "public_subnet_cidrs" {
  description = "Public Subnet の CIDR（azs の順）"
  type        = list(string)
}

variable "private_subnet_cidrs" {
  description = "Private Subnet の CIDR（azs の順）"
  type        = list(string)
}

variable "enable_nat_gateway" {
  description = "NAT Gateway を作成するか"
  type        = bool
  default     = false
}
