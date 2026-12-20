data "aws_caller_identity" "current" {}

locals {
  name_prefix = "${var.project}-${var.environment}"
}
