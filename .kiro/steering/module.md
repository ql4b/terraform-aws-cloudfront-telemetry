# terraform-aws-cloudfront-telemetry — maintainer steering

Usage, inputs and consumer-facing constraints live in `README.md`. This file
covers what a change must not break, and how to check it.

## Invariants

- **The payload is a positional contract.** `v1|ja4|ja3|asn|requestId|signature-agent|signature-input|labels|waf`.
  Readers (Athena views, enrichment code) split on `|` and pick by index.
  Within `v1`, only append fields at the END. A reorder, removal or change of
  meaning is `v2`: a new tag, a breaking release, and coordinated readers.
- **The core's body is shared with running sites.** `functions/telemetry-core.js`
  below the header is byte-for-byte what the consuming sites run. A behaviour
  change to it is a release the sites adopt deliberately, never a refactor.
- **Never encode the string.** CloudFront URL-encodes the custom log data
  itself; encoding here double-encodes.
- **Respect the 800-byte field cap.** CloudFront truncates from the tail. Any
  new variable-length field gets a cap, and the labels must still survive the
  worst case.
- **Telemetry must never break serving.** Everything inside `telemetry()` stays
  in the try/catch; the entry always returns `siteHandler(event)`.
- **`waf` defaults to false** and its description keeps the forgery warning:
  WAF does not strip client-sent `x-amzn-waf-*` headers.
- **cloudfront-js-2.0 only.** `cf.logCustomData` and the `import` need it.
- **The guard runs whether or not the function is created** (`terraform_data.code_guard`):
  size under 10 KB, `siteHandler` defined, no second `handler`.
- **Do not claim what is unverified.** The README's "Running in production"
  names only sites that run this core.

## Local check loop

Same gates as the org reusable workflow:

```bash
terraform fmt -check -recursive
terraform init -backend=false && terraform validate
tflint --init && tflint
terraform test -filter=tests/unit.tftest.hcl
checkov --directory . --framework terraform --quiet --compact --skip-check CKV_TF_1,CKV_AWS_382
```

New behaviour gets a `run` in `tests/unit.tftest.hcl` (`command = plan`, mocked
provider). Guard and validation changes get an `expect_failures` run. A change
to the core also gets a run of the composed code in Node with `cloudfront`
stubbed (replace the import with `var cf = {logCustomData: ...}`), checking the
exact payload for a request with and without the headers.
