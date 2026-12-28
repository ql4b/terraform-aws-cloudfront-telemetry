terraform {
  required_version = ">= 1.4"

  required_providers {
    aws = {
      # key_value_store_associations on aws_cloudfront_function and
      # aws_cloudfront_key_value_store arrived in 5.27.0.
      source  = "hashicorp/aws"
      version = ">= 5.27.0"
    }
  }
}
