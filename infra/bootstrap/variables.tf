variable "project" {
  description = "リソース名の接頭辞"
  type        = string
  default     = "aws-cost-analyzer"
}

variable "region" {
  description = "メインのリージョン"
  type        = string
  default     = "ap-northeast-1"
}

variable "aws_profile" {
  description = "ローカル実行時の AWS CLI プロファイル"
  type        = string
  default     = null
}

variable "github_owner" {
  description = "GitHub のユーザー名または Organization 名"
  type        = string
}

variable "github_repo" {
  description = "GitHub のリポジトリ名"
  type        = string
}

variable "github_owner_id" {
  description = "GitHub のオーナーの数値 ID（https://api.github.com/repos/<owner>/<repo> の owner.id）"
  type        = number
}

variable "github_repo_id" {
  description = "GitHub のリポジトリの数値 ID（https://api.github.com/repos/<owner>/<repo> の id）"
  type        = number
}

variable "environments" {
  description = "環境ごとの設定。キーが環境名（dev など）"
  type = map(object({
    hosted_zone_name = string
  }))
}
