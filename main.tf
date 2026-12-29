# Composes the viewer-request CloudFront Function: telemetry core, pre-handlers,
# site handler, entry. One function per behavior, because a behavior has a
# single viewer-request slot, so the telemetry and the site's own logic share it.
# CloudFront Functions cannot import modules: composition is concatenation.

locals {
  enabled = module.this.enabled

  # The payload contract this module writes (functions/telemetry-core.js).
  payload_version = "v1"
  payload_fields = [
    "ja4", "ja3", "asn", "request_id", "signature_agent", "signature_input", "labels", "waf",
  ]

  viewer_headers = [
    "CloudFront-Viewer-JA4-Fingerprint",
    "CloudFront-Viewer-JA3-Fingerprint",
    "CloudFront-Viewer-ASN",
  ]

  code = join("\n", concat(
    [file("${path.module}/functions/telemetry-core.js")],
    var.pre_handlers,
    [coalesce(var.site_handler, file("${path.module}/functions/passthrough.js"))],
    [templatefile("${path.module}/functions/telemetry-entry.js.tftpl", { waf = var.waf })],
  ))

  # CloudFront Functions code limit.
  max_code_bytes = 10240
}

# Checks on the composed code, whether or not this module creates the function.
resource "terraform_data" "code_guard" {
  count = local.enabled ? 1 : 0

  input = sha256(local.code)

  lifecycle {
    precondition {
      condition     = length(local.code) <= local.max_code_bytes
      error_message = "The composed function is ${length(local.code)} bytes; CloudFront Functions allow ${local.max_code_bytes}. Shorten the site handler or pre-handlers."
    }
    precondition {
      condition     = var.site_handler == null || can(regex("function\\s+siteHandler\\s*\\(", var.site_handler))
      error_message = "site_handler must define function siteHandler(event)."
    }
    precondition {
      condition     = !can(regex("function\\s+handler\\s*\\(", join("\n", concat(var.pre_handlers, [var.site_handler == null ? "" : var.site_handler]))))
      error_message = "site_handler and pre_handlers must not define handler(): the module's entry does."
    }
  }
}

resource "aws_cloudfront_function" "this" {
  count = local.enabled && var.create_function ? 1 : 0

  name    = coalesce(var.function_name, module.this.id)
  runtime = "cloudfront-js-2.0"
  comment = coalesce(var.comment, "Edge telemetry (${local.payload_version} viewer-request-log-data)${var.site_handler == null ? "" : " + site handler"}")
  publish = var.publish
  code    = local.code

  key_value_store_associations = var.key_value_store_arns

  depends_on = [terraform_data.code_guard]
}

resource "aws_cloudfront_origin_request_policy" "this" {
  count = local.enabled && var.create_origin_request_policy ? 1 : 0

  name    = module.this.id
  comment = "Forward the CloudFront-Viewer JA4/JA3/ASN headers to the viewer-request telemetry function"

  headers_config {
    header_behavior = "whitelist"
    headers {
      items = distinct(concat(local.viewer_headers, var.origin_request_policy_extra_headers))
    }
  }

  cookies_config {
    cookie_behavior = "none"
  }

  query_strings_config {
    query_string_behavior = "none"
  }
}
