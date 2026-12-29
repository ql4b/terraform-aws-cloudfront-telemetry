// payload-contract: v1
//
// Telemetry core for a viewer-request CloudFront Function (cloudfront-js-2.0).
// Part of terraform-aws-cloudfront-telemetry: the module concatenates this file
// FIRST, then any pre-handlers, the site handler (siteHandler), and the entry
// (handler), so the import stays at the top of the final function. Keep it free
// of other top-level statements that could clash with the code composed after it.
//
// It writes one string per request with cf.logCustomData(), delivered as the
// `viewer-request-log-data` field of CloudFront standard logging (v2):
//
//   v1|ja4|ja3|asn|requestId|signature-agent|signature-input|labels|waf
//
// "-" for an absent value; labels space-separated. CloudFront URL-encodes the
// string itself, so it is NOT encoded here. The raw Signature is deliberately
// not carried. The field is capped at 800 bytes and truncated from the TAIL, so
// the two variable-length Web Bot Auth fields are capped to keep the labels
// intact. Readers parse by position: append new fields at the END only; a
// reorder or removal is v2.
//
// waf (field 8): AWS WAF Bot Control labels as "<bot>;<signal>" (two comma
// lists, read from the x-amzn-waf-bot / x-amzn-waf-sig headers a web ACL
// inserts via label interpolation), or "-". Written ONLY when the entry calls
// telemetry(event, { waf: true }) (module input `waf`), which is safe only
// behind a web ACL that blocks inbound x-amzn-waf-* headers: WAF does not strip
// client-sent ones, so anywhere else the values would be forgeable.
import cf from 'cloudfront';

function telemetry(event, opts) {
  try {
    var req = event.request;
    var h = req.headers;
    var ja4 = (h['cloudfront-viewer-ja4-fingerprint'] || {}).value || "-";
    var ja3 = (h['cloudfront-viewer-ja3-fingerprint'] || {}).value || "-";
    var asn = (h['cloudfront-viewer-asn'] || {}).value || "-";
    var ua = (h['user-agent'] || {}).value || "-";
    var requestId = event.context ? event.context.requestId : "-";

    // '|' would corrupt the delimited payload; it never legitimately appears in
    // a Structured-Fields value, so sanitise it (and CR/LF) with one replace().
    function safe(v) { return v ? v.replace(/[|\r\n]/g, " ") : ""; }
    function cap(v, n) { return v ? v.slice(0, n) : "-"; }
    var sigAgent = safe((h['signature-agent'] || {}).value);
    var sigInput = safe((h['signature-input'] || {}).value);

    // proto_mismatch: a browser UA (Mozilla/5.0 without a "compatible;" bot
    // marker) whose JA4 ALPN (chars 9-10 of the prefix) is not h2/h3. Mirrors
    // enrichment.py detect_anomalies(); an observation, not a verdict.
    var labels = [];
    if (ja4 !== "-" && ja4 !== "unknown" &&
        ua.indexOf("Mozilla/5.0") === 0 && ua.indexOf("compatible;") === -1) {
      var prefix = ja4.split("_")[0];
      if (prefix.length >= 10) {
        var alpn = prefix.slice(8, 10);
        if (alpn !== "h2" && alpn !== "h3") labels.push("proto_mismatch");
      }
    }
    var labelField = labels.length ? labels.join(" ") : "-";

    // x-amzn-waf-bot present (even empty) = WAF ran. ';' separates the two
    // lists, so strip it from the values along with '|' / CR / LF.
    var wafField = "-";
    if (opts && opts.waf && h['x-amzn-waf-bot']) {
      var wafBot = safe(h['x-amzn-waf-bot'].value).replace(/;/g, " ");
      var wafSig = safe((h['x-amzn-waf-sig'] || {}).value).replace(/;/g, " ");
      wafField = wafBot.slice(0, 160) + ";" + wafSig.slice(0, 100);
    }

    cf.logCustomData(
      "v1|" + ja4 + "|" + ja3 + "|" + asn + "|" + requestId + "|" +
      cap(sigAgent, 100) + "|" + cap(sigInput, 300) + "|" + labelField + "|" +
      wafField
    );
  } catch (e) { /* telemetry must never break serving */ }
}
