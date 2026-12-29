# basic

A CloudFront distribution in front of an S3 bucket, with the module's telemetry function on the default behavior, a small site handler (append `index.html` to directory paths), the module's origin request policy for the viewer headers, and standard logging (v2) that writes the payload to S3.

```bash
terraform init
terraform apply \
  -var origin_bucket_regional_domain_name=my-site.s3.us-east-1.amazonaws.com \
  -var logs_bucket_arn=arn:aws:s3:::my-cf-logs
```

The origin bucket's access (Origin Access Control and its bucket policy) and the logs bucket's policy for CloudFront log delivery are not part of the example.

Request the distribution a few times. After a few minutes the access-log objects in the logs bucket carry a `viewer-request-log-data` field on every row:

```
v1|t13d1516h2_8daaf6152771_02713d6af862|<ja3>|16509|<request id>|-|-|-|-
```

URL-decoded here (CloudFront writes it URL-encoded). `-` marks an absent value: a request without Web Bot Auth headers, and no WAF field, since the example sets no web ACL and leaves `waf = false`.

This creates a CloudFront distribution, a CloudFront Function, an origin request policy and a log delivery, which are billed by use. Run `terraform destroy` when done.
