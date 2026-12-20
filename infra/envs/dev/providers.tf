locals {
  default_tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

# 認証情報は環境変数から取る（ローカルは AWS_PROFILE、CI は OIDC）
provider "aws" {
  region = var.region

  default_tags {
    tags = local.default_tags
  }
}
