variable "site_handler" {
  type        = string
  default     = null
  description = <<-EOT
    JavaScript source that defines `function siteHandler(event)` and returns the
    request or a response, as a viewer-request handler would. Composed after the
    telemetry core and `pre_handlers`. Null: pass the request through untouched
    (telemetry only). Must not declare `handler` or import `cloudfront` (the core
    already does).
  EOT
}

variable "pre_handlers" {
  type        = list(string)
  default     = []
  description = "JavaScript sources composed between the telemetry core and `site_handler`, in order: shared helpers the site handler calls (a path guard, a canonicalizer)."
}

variable "waf" {
  type        = bool
  default     = false
  description = <<-EOT
    Write AWS WAF Bot Control labels into payload field 8, from the
    x-amzn-waf-bot / x-amzn-waf-sig request headers. Set true ONLY when every
    behavior using this function sits behind a web ACL that inserts those headers
    and blocks client-sent x-amzn-waf-* headers: WAF does not strip them, so
    without that rule the values are forgeable.
  EOT
}

variable "create_function" {
  type        = bool
  default     = true
  description = "Create the CloudFront Function. False: only compose the code (output `code`) for a function managed elsewhere."
}

variable "function_name" {
  type        = string
  default     = null
  description = "Name of the CloudFront Function. Null: the label id (`module.this.id`). Set it to adopt an existing function without renaming it: a rename replaces the function, and CloudFront cannot delete one a distribution still uses."
}

variable "comment" {
  type        = string
  default     = null
  description = "CloudFront Function comment. Null: a default naming the payload contract."
}

variable "publish" {
  type        = bool
  default     = true
  description = "Publish the function to LIVE on every change (a distribution associates the LIVE stage)."
}

variable "key_value_store_arns" {
  type        = list(string)
  default     = []
  description = "CloudFront KeyValueStore ARNs to associate with the function, for a site handler that reads one (at most one per function)."

  validation {
    condition     = length(var.key_value_store_arns) <= 1
    error_message = "A CloudFront Function can be associated with at most one KeyValueStore."
  }
}

variable "create_origin_request_policy" {
  type        = bool
  default     = false
  description = <<-EOT
    Create an origin request policy that forwards the CloudFront-Viewer JA4, JA3
    and ASN headers (and `origin_request_policy_extra_headers`), with no cookies
    or query strings. A viewer-request function sees those headers only when
    the behavior's origin request policy includes them. False: add output
    `viewer_headers` to your own policy instead.
  EOT
}

variable "origin_request_policy_extra_headers" {
  type        = list(string)
  default     = []
  description = "Additional headers to whitelist in the created origin request policy."
}
