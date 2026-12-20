variable "name_prefix" {
  description = "リソース名の接頭辞（例: aws-cost-analyzer-dev）"
  type        = string
}

variable "vpc_cidr" {
  description = "VPC の CIDR"
  type        = string

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr は CIDR 形式で指定してください。"
  }
}

variable "azs" {
  description = "使用する AZ（2 つ以上）"
  type        = list(string)

  validation {
    condition     = length(var.azs) >= 2
    error_message = "ALB と RDS のサブネットグループの要件により、AZ は 2 つ以上必要です。"
  }
}

variable "public_subnet_cidrs" {
  description = "Public Subnet の CIDR。azs と同じ順番・同じ数"
  type        = list(string)

  validation {
    condition     = length(var.public_subnet_cidrs) == length(var.azs)
    error_message = "public_subnet_cidrs は azs と同じ数にしてください。"
  }
}

variable "private_subnet_cidrs" {
  description = "Private Subnet の CIDR。azs と同じ順番・同じ数"
  type        = list(string)

  validation {
    condition     = length(var.private_subnet_cidrs) == length(var.azs)
    error_message = "private_subnet_cidrs は azs と同じ数にしてください。"
  }
}

variable "enable_nat_gateway" {
  description = "NAT Gateway を作成するか（1 つだけ、最初の AZ に作成）"
  type        = bool
  default     = false
}
