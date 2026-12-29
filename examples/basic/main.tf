# Basic example: edge telemetry on a CloudFront distribution in front of an S3
# bucket, with a small site handler (append index.html to directory paths),
# and CloudFront standard logging (v2) carrying the payload to S3.
#
# CloudFront and its log delivery are global: the provider must be us-east-1.

provider "aws" {
  region = "us-east-1"
}

variable "origin_bucket_regional_domain_name" {
  description = "Regional domain name of the S3 origin bucket (with Origin Access Control set up separately)."
  type        = string
}

variable "logs_bucket_arn" {
  description = "ARN of the S3 bucket that receives the access logs (its policy must allow CloudFront log delivery)."
  type        = string
}

module "telemetry" {
  source = "../../"

  namespace = "acme"
  name      = "site"

  site_handler = <<-EOT
    function siteHandler(event) {
      var req = event.request;
      if (req.uri.endsWith("/")) req.uri += "index.html";
      return req;
    }
  EOT

  # One policy for the behavior: the three viewer headers, no cookies or query strings.
  create_origin_request_policy = true
}

resource "aws_cloudfront_distribution" "this" {
  #checkov:skip=CKV_AWS_86:Logging is standard logging v2 (aws_cloudwatch_log_delivery below), which this check does not see.
  #checkov:skip=CKV_AWS_174:Example uses the default *.cloudfront.net certificate.
  #checkov:skip=CKV2_AWS_42:Example uses the default *.cloudfront.net certificate.
  #checkov:skip=CKV_AWS_68:Example only; attach a web ACL in real deployments (and set waf = true only behind one).
  #checkov:skip=CKV2_AWS_47:Example only; no web ACL attached.
  #checkov:skip=CKV_AWS_310:Example has a single origin.
  #checkov:skip=CKV_AWS_374:Example only; geo restriction is a site decision.
  #checkov:skip=CKV2_AWS_32:Example only; add a response headers policy in real deployments.
  enabled             = true
  default_root_object = "index.html"

  origin {
    origin_id   = "s3"
    domain_name = var.origin_bucket_regional_domain_name
  }

  default_cache_behavior {
    target_origin_id         = "s3"
    viewer_protocol_policy   = "redirect-to-https"
    allowed_methods          = ["GET", "HEAD"]
    cached_methods           = ["GET", "HEAD"]
    cache_policy_id          = "658327ea-f89d-4fab-a63d-7e88639e58f6" # Managed-CachingOptimized
    origin_request_policy_id = module.telemetry.origin_request_policy_id

    function_association {
      event_type   = "viewer-request"
      function_arn = module.telemetry.function_arn
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}

# Standard logging (v2): the payload arrives in the viewer-request-log-data field.
resource "aws_cloudwatch_log_delivery_source" "cf" {
  name         = "acme-site-cf-access-logs"
  log_type     = "ACCESS_LOGS"
  resource_arn = aws_cloudfront_distribution.this.arn
}

resource "aws_cloudwatch_log_delivery_destination" "s3" {
  name          = "acme-site-cf-logs-s3"
  output_format = "json"

  delivery_destination_configuration {
    destination_resource_arn = var.logs_bucket_arn
  }
}

resource "aws_cloudwatch_log_delivery" "cf" {
  delivery_source_name     = aws_cloudwatch_log_delivery_source.cf.name
  delivery_destination_arn = aws_cloudwatch_log_delivery_destination.s3.arn

  record_fields = [
    "date", "time", "c-ip", "cs-method", "cs(Host)", "cs-uri-stem", "sc-status",
    "cs(User-Agent)", "x-edge-request-id", "time-taken",
    module.telemetry.log_record_field,
  ]
}

output "function_arn" {
  value = module.telemetry.function_arn
}
