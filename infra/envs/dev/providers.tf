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

# CloudFront 用の ACM / WAF
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = local.default_tags
  }
}
