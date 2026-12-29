# terraform-aws-cloudfront-telemetry

Edge telemetry for a CloudFront distribution, written into the access log itself. A viewer-request CloudFront Function reads what only the edge knows (the JA4 and JA3 TLS fingerprints, the client ASN, the Web Bot Auth headers, optionally AWS WAF Bot Control labels) and writes it with [`cf.logCustomData()`](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/general-helper-methods.html) into the same access-log row as the request. No second stream, no Lambda, no join.

The module composes that function with your own viewer-request logic, since a behavior has a single viewer-request slot.

For the whole setup around it (standard logging v2 into a partitioned S3 prefix, a Glue table with partition projection, a view and the queries it enables), see [CloudFront Access Logs as an Analytics Source](https://cloudless.sh/log/cloudfront-edge-telemetry/).

## The payload

One pipe-delimited string per request, delivered as the `viewer-request-log-data` field of [CloudFront standard logging (v2)](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/standard-logging.html):

```
v1|ja4|ja3|asn|requestId|signature-agent|signature-input|labels|waf
```

| # | Field | Source |
|---|---|---|
| 0 | `v1` | version tag of this layout |
| 1 | `ja4` | `CloudFront-Viewer-JA4-Fingerprint` |
| 2 | `ja3` | `CloudFront-Viewer-JA3-Fingerprint` |
| 3 | `asn` | `CloudFront-Viewer-ASN` |
| 4 | `requestId` | the request id (matches `x-edge-request-id`) |
| 5 | `signature-agent` | the `Signature-Agent` header, up to 100 characters |
| 6 | `signature-input` | the `Signature-Input` header, up to 300 characters |
| 7 | `labels` | space-separated edge labels; today only `proto_mismatch` (a browser user-agent whose TLS ALPN is not h2/h3) |
| 8 | `waf` | Bot Control labels as `<bot>;<signal>`, two comma lists, only when `waf = true` |

- `-` marks an absent value.
- `|`, CR and LF inside a value are replaced by a space, so the split is safe.
- CloudFront URL-encodes the string itself. The function does not.
- The raw `Signature` is not carried: it is long and it is only useful with the full request.
- CloudFront caps the field at 800 bytes and truncates from the end. The two variable-length Web Bot Auth fields are capped so the labels survive.
- Telemetry never breaks serving: any error inside it is swallowed and the request continues.

**Compatibility.** Readers parse by position. New fields are only ever appended at the end, within `v1`. A reorder or removal would be `v2`, with a new tag, so a reader that checks the tag never misreads shifted fields.

## Usage

```hcl
module "telemetry" {
  source  = "ql4b/cloudfront-telemetry/aws"
  version = "~> 1.0"

  namespace = "acme"
  name      = "site"

  # Optional: your own viewer-request logic, as siteHandler(event).
  site_handler = file("${path.module}/functions/site.js")

  # Optional: forward the three viewer headers with a dedicated policy.
  create_origin_request_policy = true
}

resource "aws_cloudfront_distribution" "this" {
  # ...
  default_cache_behavior {
    # ...
    origin_request_policy_id = module.telemetry.origin_request_policy_id

    function_association {
      event_type   = "viewer-request"
      function_arn = module.telemetry.function_arn
    }
  }
}
```

Then add `module.telemetry.log_record_field` to the `record_fields` of the distribution's standard logging (v2) delivery. [`examples/basic`](examples/basic) has the full setup, log delivery included.

### Three things the distribution must do

1. **Associate the function** with every behavior you want measured, at `viewer-request`.
2. **Forward the viewer headers.** A viewer-request function sees `CloudFront-Viewer-JA4-Fingerprint`, `-JA3-Fingerprint` and `-ASN` only when the behavior's origin request policy includes them. Use `create_origin_request_policy = true`, or add `module.telemetry.viewer_headers` to your own policy. Without them, fields 1 to 3 are `-`.
3. **Log the field.** Standard logging v2 with `viewer-request-log-data` in `record_fields`. Legacy (v1) logging does not carry it.

### Composition

CloudFront Functions cannot import modules, so the function is one file, concatenated in this order:

1. the telemetry core (`functions/telemetry-core.js`, which holds the `import cf from 'cloudfront'`);
2. `pre_handlers`, in order: helpers your handler calls;
3. `site_handler`: your `function siteHandler(event)`, or a passthrough when null;
4. the entry: `handler(event)` runs `telemetry(event, { waf })`, then `return siteHandler(event)`.

Telemetry runs first, so requests your handler redirects or rejects are logged too. Your code must not define `handler` or import `cloudfront`. The composed code must stay under the 10 KB CloudFront Functions limit. A guard checks all three at plan time. To manage the function yourself, set `create_function = false` and use the `code` output.

### WAF Bot Control labels

`waf = true` adds field 8 from the `x-amzn-waf-bot` and `x-amzn-waf-sig` request headers, which a web ACL inserts with label interpolation.

**Set it only behind a web ACL that blocks client-sent `x-amzn-waf-*` headers.** AWS WAF does not strip headers a client sends, so without such a rule anyone can write these values. Field 8 is then forgeable, and it should be ignored.

## Adopting an existing function

To move a function you already run into the module without replacing it, keep its name and tell Terraform the resource moved:

```hcl
module "telemetry" {
  source  = "ql4b/cloudfront-telemetry/aws"
  version = "~> 1.1"

  function_name = "ExistingFunctionName" # exactly the current name
  comment       = "the current comment"   # optional; avoids an in-place comment change
  site_handler  = file("${path.module}/functions/site.js")
}

moved {
  from = aws_cloudfront_function.site
  to   = module.telemetry.aws_cloudfront_function.this[0]
}
```

The plan should then show an in-place update of the code only (comment lines differ), never a replacement.

## Reading it in Athena

With a Glue table over the v2 logs (JSON output), split the field once and pick by position. The version check keeps a different layout from being read as shifted fields:

```sql
WITH p AS (
  SELECT l.*,
         split(COALESCE(TRY(url_decode("viewer-request-log-data")), "viewer-request-log-data"), '|') AS parts
  FROM cloudfront_logs_raw l
), v AS (
  SELECT p.*, CASE WHEN element_at(parts, 1) = 'v1' THEN slice(parts, 2, cardinality(parts)) END AS f
  FROM p
)
SELECT
  NULLIF(element_at(f, 1), '-')                            AS ja4,
  NULLIF(element_at(f, 2), '-')                            AS ja3,
  TRY_CAST(NULLIF(element_at(f, 3), '-') AS integer)       AS asn,
  NULLIF(element_at(f, 5), '-')                            AS signature_agent,
  regexp_extract(element_at(f, 6), ';\s*keyid\s*=\s*"?([^;,"]*)', 1) AS wba_keyid,
  filter(split(COALESCE(NULLIF(element_at(f, 7), '-'), ''), ' '), x -> x <> '') AS edge_labels,
  NULLIF(split_part(element_at(f, 8), ';', 1), '-')        AS waf_bot_labels
FROM v;
```

A fuller view (a traffic `kind` column, the Web Bot Auth key id, WAF categories) and example queries are in [the article](https://cloudless.sh/log/cloudfront-edge-telemetry/#step-4-a-view-that-gives-it-meaning).

## What it does not do

- **It does not verify Web Bot Auth signatures.** It records the signer and the signature parameters. Verifying needs the full request and the signer's key directory, off the edge.
- **Labels are observations, not verdicts.** `proto_mismatch` flags a combination worth a look. It blocks nothing.
- **It only knows what CloudFront exposes.** Fields 1 to 3 come from the viewer headers; when CloudFront does not provide one, the field is `-`.

## Running in production

The same core writes this payload on `x402.cloudless.sh` (since 2026-11-16), `wba.cloudless.sh` (since 2026-11-18) and `agent.cloudless.sh` (since 2026-12-26), where an Athena view and an enrichment Lambda parse it by position.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.4 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 5.27.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | >= 5.27.0 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_this"></a> [this](#module\_this) | cloudposse/label/null | 0.25.0 |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_cloudfront_function.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudfront_function) | resource |
| [aws_cloudfront_origin_request_policy.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudfront_origin_request_policy) | resource |
| [terraform_data.code_guard](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_additional_tag_map"></a> [additional\_tag\_map](#input\_additional\_tag\_map) | Additional key-value pairs to add to each map in `tags_as_list_of_maps`. Not added to `tags` or `id`.<br/>This is for some rare cases where resources want additional configuration of tags<br/>and therefore take a list of maps with tag key, value, and additional configuration. | `map(string)` | `{}` | no |
| <a name="input_attributes"></a> [attributes](#input\_attributes) | ID element. Additional attributes (e.g. `workers` or `cluster`) to add to `id`,<br/>in the order they appear in the list. New attributes are appended to the<br/>end of the list. The elements of the list are joined by the `delimiter`<br/>and treated as a single ID element. | `list(string)` | `[]` | no |
| <a name="input_comment"></a> [comment](#input\_comment) | CloudFront Function comment. Null: a default naming the payload contract. | `string` | `null` | no |
| <a name="input_context"></a> [context](#input\_context) | Single object for setting entire context at once.<br/>See description of individual variables for details.<br/>Leave string and numeric variables as `null` to use default value.<br/>Individual variable settings (non-null) override settings in context object,<br/>except for attributes, tags, and additional\_tag\_map, which are merged. | `any` | <pre>{<br/>  "additional_tag_map": {},<br/>  "attributes": [],<br/>  "delimiter": null,<br/>  "descriptor_formats": {},<br/>  "enabled": true,<br/>  "environment": null,<br/>  "id_length_limit": null,<br/>  "label_key_case": null,<br/>  "label_order": [],<br/>  "label_value_case": null,<br/>  "labels_as_tags": [<br/>    "unset"<br/>  ],<br/>  "name": null,<br/>  "namespace": null,<br/>  "regex_replace_chars": null,<br/>  "stage": null,<br/>  "tags": {},<br/>  "tenant": null<br/>}</pre> | no |
| <a name="input_create_function"></a> [create\_function](#input\_create\_function) | Create the CloudFront Function. False: only compose the code (output `code`) for a function managed elsewhere. | `bool` | `true` | no |
| <a name="input_create_origin_request_policy"></a> [create\_origin\_request\_policy](#input\_create\_origin\_request\_policy) | Create an origin request policy that forwards the CloudFront-Viewer JA4, JA3<br/>and ASN headers (and `origin_request_policy_extra_headers`), with no cookies<br/>or query strings. A viewer-request function sees those headers only when<br/>the behavior's origin request policy includes them. False: add output<br/>`viewer_headers` to your own policy instead. | `bool` | `false` | no |
| <a name="input_delimiter"></a> [delimiter](#input\_delimiter) | Delimiter to be used between ID elements.<br/>Defaults to `-` (hyphen). Set to `""` to use no delimiter at all. | `string` | `null` | no |
| <a name="input_descriptor_formats"></a> [descriptor\_formats](#input\_descriptor\_formats) | Describe additional descriptors to be output in the `descriptors` output map.<br/>Map of maps. Keys are names of descriptors. Values are maps of the form<br/>`{<br/>   format = string<br/>   labels = list(string)<br/>}`<br/>(Type is `any` so the map values can later be enhanced to provide additional options.)<br/>`format` is a Terraform format string to be passed to the `format()` function.<br/>`labels` is a list of labels, in order, to pass to `format()` function.<br/>Label values will be normalized before being passed to `format()` so they will be<br/>identical to how they appear in `id`.<br/>Default is `{}` (`descriptors` output will be empty). | `any` | `{}` | no |
| <a name="input_enabled"></a> [enabled](#input\_enabled) | Set to false to prevent the module from creating any resources | `bool` | `null` | no |
| <a name="input_environment"></a> [environment](#input\_environment) | ID element. Usually used for region e.g. 'uw2', 'us-west-2', OR role 'prod', 'staging', 'dev', 'UAT' | `string` | `null` | no |
| <a name="input_function_name"></a> [function\_name](#input\_function\_name) | Name of the CloudFront Function. Null: the label id (`module.this.id`). Set it to adopt an existing function without renaming it: a rename replaces the function, and CloudFront cannot delete one a distribution still uses. | `string` | `null` | no |
| <a name="input_id_length_limit"></a> [id\_length\_limit](#input\_id\_length\_limit) | Limit `id` to this many characters (minimum 6).<br/>Set to `0` for unlimited length.<br/>Set to `null` for keep the existing setting, which defaults to `0`.<br/>Does not affect `id_full`. | `number` | `null` | no |
| <a name="input_key_value_store_arns"></a> [key\_value\_store\_arns](#input\_key\_value\_store\_arns) | CloudFront KeyValueStore ARNs to associate with the function, for a site handler that reads one (at most one per function). | `list(string)` | `[]` | no |
| <a name="input_label_key_case"></a> [label\_key\_case](#input\_label\_key\_case) | Controls the letter case of the `tags` keys (label names) for tags generated by this module.<br/>Does not affect keys of tags passed in via the `tags` input.<br/>Possible values: `lower`, `title`, `upper`.<br/>Default value: `title`. | `string` | `null` | no |
| <a name="input_label_order"></a> [label\_order](#input\_label\_order) | The order in which the labels (ID elements) appear in the `id`.<br/>Defaults to ["namespace", "environment", "stage", "name", "attributes"].<br/>You can omit any of the 6 labels ("tenant" is the 6th), but at least one must be present. | `list(string)` | `null` | no |
| <a name="input_label_value_case"></a> [label\_value\_case](#input\_label\_value\_case) | Controls the letter case of ID elements (labels) as included in `id`,<br/>set as tag values, and output by this module individually.<br/>Does not affect values of tags passed in via the `tags` input.<br/>Possible values: `lower`, `title`, `upper` and `none` (no transformation).<br/>Set this to `title` and set `delimiter` to `""` to yield Pascal Case IDs.<br/>Default value: `lower`. | `string` | `null` | no |
| <a name="input_labels_as_tags"></a> [labels\_as\_tags](#input\_labels\_as\_tags) | Set of labels (ID elements) to include as tags in the `tags` output.<br/>Default is to include all labels.<br/>Tags with empty values will not be included in the `tags` output.<br/>Set to `[]` to suppress all generated tags.<br/>**Notes:**<br/>  The value of the `name` tag, if included, will be the `id`, not the `name`.<br/>  Unlike other `null-label` inputs, the initial setting of `labels_as_tags` cannot be<br/>  changed in later chained modules. Attempts to change it will be silently ignored. | `set(string)` | <pre>[<br/>  "default"<br/>]</pre> | no |
| <a name="input_name"></a> [name](#input\_name) | ID element. Usually the component or solution name, e.g. 'app' or 'jenkins'.<br/>This is the only ID element not also included as a `tag`.<br/>The "name" tag is set to the full `id` string. There is no tag with the value of the `name` input. | `string` | `null` | no |
| <a name="input_namespace"></a> [namespace](#input\_namespace) | ID element. Usually an abbreviation of your organization name, e.g. 'eg' or 'cp', to help ensure generated IDs are globally unique | `string` | `null` | no |
| <a name="input_origin_request_policy_extra_headers"></a> [origin\_request\_policy\_extra\_headers](#input\_origin\_request\_policy\_extra\_headers) | Additional headers to whitelist in the created origin request policy. | `list(string)` | `[]` | no |
| <a name="input_pre_handlers"></a> [pre\_handlers](#input\_pre\_handlers) | JavaScript sources composed between the telemetry core and `site_handler`, in order: shared helpers the site handler calls (a path guard, a canonicalizer). | `list(string)` | `[]` | no |
| <a name="input_publish"></a> [publish](#input\_publish) | Publish the function to LIVE on every change (a distribution associates the LIVE stage). | `bool` | `true` | no |
| <a name="input_regex_replace_chars"></a> [regex\_replace\_chars](#input\_regex\_replace\_chars) | Terraform regular expression (regex) string.<br/>Characters matching the regex will be removed from the ID elements.<br/>If not set, `"/[^a-zA-Z0-9-]/"` is used to remove all characters other than hyphens, letters and digits. | `string` | `null` | no |
| <a name="input_site_handler"></a> [site\_handler](#input\_site\_handler) | JavaScript source that defines `function siteHandler(event)` and returns the<br/>request or a response, as a viewer-request handler would. Composed after the<br/>telemetry core and `pre_handlers`. Null: pass the request through untouched<br/>(telemetry only). Must not declare `handler` or import `cloudfront` (the core<br/>already does). | `string` | `null` | no |
| <a name="input_stage"></a> [stage](#input\_stage) | ID element. Usually used to indicate role, e.g. 'prod', 'staging', 'source', 'build', 'test', 'deploy', 'release' | `string` | `null` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Additional tags (e.g. `{'BusinessUnit': 'XYZ'}`).<br/>Neither the tag keys nor the tag values will be modified by this module. | `map(string)` | `{}` | no |
| <a name="input_tenant"></a> [tenant](#input\_tenant) | ID element \_(Rarely used, not included by default)\_. A customer identifier, indicating who this instance of a resource is for | `string` | `null` | no |
| <a name="input_waf"></a> [waf](#input\_waf) | Write AWS WAF Bot Control labels into payload field 8, from the<br/>x-amzn-waf-bot / x-amzn-waf-sig request headers. Set true ONLY when every<br/>behavior using this function sits behind a web ACL that inserts those headers<br/>and blocks client-sent x-amzn-waf-* headers: WAF does not strip them, so<br/>without that rule the values are forgeable. | `bool` | `false` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_code"></a> [code](#output\_code) | The composed function source (core, pre-handlers, site handler, entry). |
| <a name="output_function_arn"></a> [function\_arn](#output\_function\_arn) | ARN of the CloudFront Function, for a behavior's viewer-request function association. Null when not created. |
| <a name="output_function_name"></a> [function\_name](#output\_function\_name) | Name of the CloudFront Function. Null when not created. |
| <a name="output_log_record_field"></a> [log\_record\_field](#output\_log\_record\_field) | The CloudFront standard logging (v2) record field that carries the payload. Add it to the log delivery's record\_fields. |
| <a name="output_origin_request_policy_id"></a> [origin\_request\_policy\_id](#output\_origin\_request\_policy\_id) | ID of the created origin request policy. Null when not created. |
| <a name="output_payload_fields"></a> [payload\_fields](#output\_payload\_fields) | Names of the payload fields after the version tag, in order. |
| <a name="output_payload_version"></a> [payload\_version](#output\_payload\_version) | Version tag of the payload layout (its first pipe-delimited field). |
| <a name="output_viewer_headers"></a> [viewer\_headers](#output\_viewer\_headers) | Headers the behavior's origin request policy must forward for the function to read JA4, JA3 and ASN. |
<!-- END_TF_DOCS -->

## License

Apache 2.0. See [LICENCE](LICENCE).

<img src="https://ql4b.net/p.gif?s=readme&i=terraform-aws-cloudfront-telemetry" width="1" height="1" alt="">
