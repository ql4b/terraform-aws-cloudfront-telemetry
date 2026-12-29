// Default site handler: no viewer-request logic of its own. Telemetry only;
// the request passes through untouched. Used when var.site_handler is null.
function siteHandler(event) {
  return event.request;
}
