output "function_arn" {
  description = "ARN of the CloudFront Function, for a behavior's viewer-request function association. Null when not created."
  value       = one(aws_cloudfront_function.this[*].arn)
}

output "function_name" {
  description = "Name of the CloudFront Function. Null when not created."
  value       = one(aws_cloudfront_function.this[*].name)
}

output "code" {
  description = "The composed function source (core, pre-handlers, site handler, entry)."
  value       = local.code
}

output "origin_request_policy_id" {
  description = "ID of the created origin request policy. Null when not created."
  value       = one(aws_cloudfront_origin_request_policy.this[*].id)
}

output "viewer_headers" {
  description = "Headers the behavior's origin request policy must forward for the function to read JA4, JA3 and ASN."
  value       = local.viewer_headers
}

output "log_record_field" {
  description = "The CloudFront standard logging (v2) record field that carries the payload. Add it to the log delivery's record_fields."
  value       = "viewer-request-log-data"
}

output "payload_version" {
  description = "Version tag of the payload layout (its first pipe-delimited field)."
  value       = local.payload_version
}

output "payload_fields" {
  description = "Names of the payload fields after the version tag, in order."
  value       = local.payload_fields
}
