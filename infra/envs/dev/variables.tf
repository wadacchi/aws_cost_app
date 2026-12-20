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
