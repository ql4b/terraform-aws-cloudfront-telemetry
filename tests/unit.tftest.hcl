# Plan-only unit tests with a mocked provider: no AWS calls.
# terraform test -filter=tests/unit.tftest.hcl

mock_provider "aws" {}

variables {
  namespace = "acme"
  name      = "site"
}

run "defaults_compose_core_passthrough_and_entry" {
  command = plan

  assert {
    condition     = length(aws_cloudfront_function.this) == 1
    error_message = "One function by default."
  }
  assert {
    condition     = startswith(output.code, "// payload-contract: v1")
    error_message = "The core comes first."
  }
  assert {
    condition     = strcontains(output.code, "import cf from 'cloudfront';")
    error_message = "The core's import is in the composed code."
  }
  assert {
    condition     = strcontains(output.code, "function siteHandler(event) {\n  return event.request;")
    error_message = "The default site handler passes the request through."
  }
  assert {
    condition     = strcontains(output.code, "telemetry(event, { waf: false });")
    error_message = "waf defaults to false."
  }
  assert {
    condition     = endswith(trimspace(output.code), "return siteHandler(event);\n}")
    error_message = "The entry comes last."
  }
  assert {
    condition     = aws_cloudfront_function.this[0].runtime == "cloudfront-js-2.0"
    error_message = "cloudfront-js-2.0 (cf.logCustomData needs it)."
  }
  assert {
    condition     = length(aws_cloudfront_origin_request_policy.this) == 0
    error_message = "No origin request policy unless asked."
  }
  assert {
    condition     = output.log_record_field == "viewer-request-log-data" && output.payload_version == "v1"
    error_message = "Contract outputs."
  }
}

run "site_handler_and_pre_handlers_in_order" {
  command = plan

  variables {
    pre_handlers = ["function guard(r) { return null; }"]
    site_handler = "function siteHandler(event) { var x = guard(event.request); return event.request; }"
    waf          = true
  }

  assert {
    condition = (
      strcontains(output.code, "function guard(")
      && strcontains(output.code, "var x = guard(event.request)")
      && length(split("function guard(", output.code)[0]) < length(split("var x = guard", output.code)[0])
      && length(split("var x = guard", output.code)[0]) < length(split("function handler(event)", output.code)[0])
    )
    error_message = "Order: core, pre-handlers, site handler, entry."
  }
  assert {
    condition     = !strcontains(output.code, "Default site handler: no viewer-request logic")
    error_message = "The default passthrough is not added when a site handler is given."
  }
  assert {
    condition     = strcontains(output.code, "telemetry(event, { waf: true });")
    error_message = "waf = true reaches the entry."
  }
}

run "function_name_override" {
  command = plan

  variables {
    function_name = "ExistingSiteFunction"
  }

  assert {
    condition     = aws_cloudfront_function.this[0].name == "ExistingSiteFunction"
    error_message = "function_name overrides the label id."
  }
}

run "function_name_defaults_to_label_id" {
  command = plan

  assert {
    condition     = aws_cloudfront_function.this[0].name == "acme-site"
    error_message = "The default name is the label id."
  }
}

run "code_only" {
  command = plan

  variables {
    create_function = false
  }

  assert {
    condition     = length(aws_cloudfront_function.this) == 0 && output.function_arn == null
    error_message = "No function when create_function = false."
  }
  assert {
    condition     = strcontains(output.code, "function handler(event)")
    error_message = "The code is still composed."
  }
}

run "origin_request_policy" {
  command = plan

  variables {
    create_origin_request_policy        = true
    origin_request_policy_extra_headers = ["Host", "CloudFront-Viewer-ASN"]
  }

  assert {
    condition = (
      toset(aws_cloudfront_origin_request_policy.this[0].headers_config[0].headers[0].items)
      == toset(["CloudFront-Viewer-JA4-Fingerprint", "CloudFront-Viewer-JA3-Fingerprint", "CloudFront-Viewer-ASN", "Host"])
    )
    error_message = "Viewer headers plus extras, deduplicated."
  }
  assert {
    condition     = aws_cloudfront_origin_request_policy.this[0].cookies_config[0].cookie_behavior == "none"
    error_message = "No cookies forwarded."
  }
}

run "disabled_creates_nothing" {
  command = plan

  variables {
    enabled                      = false
    create_origin_request_policy = true
  }

  assert {
    condition     = length(aws_cloudfront_function.this) == 0 && length(aws_cloudfront_origin_request_policy.this) == 0
    error_message = "enabled = false creates nothing."
  }
}

run "rejects_site_handler_without_siteHandler" {
  command = plan

  variables {
    site_handler = "function other(event) { return event.request; }"
  }

  expect_failures = [terraform_data.code_guard]
}

run "rejects_a_second_handler" {
  command = plan

  variables {
    site_handler = "function siteHandler(event) { return event.request; }\nfunction handler(event) { return event.request; }"
  }

  expect_failures = [terraform_data.code_guard]
}

run "rejects_oversized_code" {
  command = plan

  variables {
    pre_handlers = [join("", [for i in range(0, 1000) : "// padding-x"])]
  }

  expect_failures = [terraform_data.code_guard]
}

run "rejects_two_key_value_stores" {
  command = plan

  variables {
    key_value_store_arns = ["arn:aws:cloudfront::111111111111:key-value-store/a", "arn:aws:cloudfront::111111111111:key-value-store/b"]
  }

  expect_failures = [var.key_value_store_arns]
}
