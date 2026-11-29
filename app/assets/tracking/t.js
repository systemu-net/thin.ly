/*! thin.ly conversion tracking — https://thin.ly/developers
 *
 * Install once, on every page of the site your campaign links point at:
 *
 *   <script async src="https://thin.ly/t.js"></script>
 *   <script>
 *     window.thinly = window.thinly || function () { (thinly.q = thinly.q || []).push(arguments) };
 *   </script>
 *
 * Then report the moment that matters:
 *
 *   thinly("conversion", { event: "signup" });
 *   thinly("conversion", { event: "purchase", value: 49, currency: "USD", id: "order-1042" });
 *
 * No code on the thank-you page? Mark the script tag instead and the
 * conversion fires when that page loads:
 *
 *   <script async src="https://thin.ly/t.js" data-conversion="signup"></script>
 *
 * What it does: when a visitor arrives through a thin.ly campaign link the URL
 * carries ?tly_cid=<click id>. This script remembers that id in first-party
 * storage on YOUR site for 30 days and sends it back with each conversion, so
 * thin.ly can credit the link, channel and campaign that earned it. It sets no
 * third-party cookies and collects nothing else.
 */
(function (w, d) {
  "use strict";

  var PARAM = "tly_cid";
  var KEY = "tly_cid";
  var MAX_AGE_DAYS = 30;
  var script = d.currentScript;
  var origin = "https://thin.ly";
  try { if (script && script.src) origin = new URL(script.src).origin; } catch (e) { /* keep default */ }

  function validId(id) { return typeof id === "string" && /^[A-Za-z0-9_-]{8,40}$/.test(id); }

  function store(id) {
    var record = JSON.stringify({ v: id, t: Date.now() });
    try { w.localStorage.setItem(KEY, record); } catch (e) { /* private mode */ }
    try {
      d.cookie = KEY + "=" + encodeURIComponent(id) + "; path=/; max-age=" + MAX_AGE_DAYS * 86400 + "; SameSite=Lax" +
        (w.location.protocol === "https:" ? "; Secure" : "");
    } catch (e) { /* cookies disabled */ }
  }

  function stored() {
    try {
      var record = JSON.parse(w.localStorage.getItem(KEY) || "null");
      if (record && validId(record.v) && Date.now() - record.t < MAX_AGE_DAYS * 864e5) return record.v;
    } catch (e) { /* fall through to cookie */ }
    var match = d.cookie.match(new RegExp("(?:^|; )" + KEY + "=([^;]+)"));
    var id = match ? decodeURIComponent(match[1]) : null;
    return validId(id) ? id : null;
  }

  // Capture the id from the landing URL, then tidy it out of the address bar.
  function capture() {
    var id = null;
    try {
      var url = new URL(w.location.href);
      id = url.searchParams.get(PARAM);
      if (validId(id)) {
        store(id);
        url.searchParams.delete(PARAM);
        if (w.history && w.history.replaceState) {
          w.history.replaceState(w.history.state, d.title, url.pathname + url.search + url.hash);
        }
      }
    } catch (e) { /* very old browser: nothing to capture */ }
    return validId(id) ? id : stored();
  }

  var clickId = capture();

  function conversion(props) {
    props = props || {};
    var id = clickId || stored();
    if (!id) return false; // visitor did not arrive through a thin.ly link

    var body = JSON.stringify({
      cid: id,
      event: props.event || props.name || "conversion",
      value: props.value,
      currency: props.currency,
      id: props.id || props.order_id
    });
    var endpoint = origin + "/api/v1/conversions/track";
    try {
      // text/plain keeps this a "simple" request: no CORS preflight, and
      // keepalive lets it finish even if the page is navigating away.
      w.fetch(endpoint, { method: "POST", mode: "cors", keepalive: true, credentials: "omit",
        headers: { "Content-Type": "text/plain" }, body: body });
    } catch (e) {
      if (w.navigator && w.navigator.sendBeacon) w.navigator.sendBeacon(endpoint, body);
    }
    return true;
  }

  function dispatch(args) {
    var command = args[0];
    if (command === "conversion") return conversion(args[1]);
    if (command === "clickId") return clickId || stored();
    return undefined;
  }

  var queued = (w.thinly && w.thinly.q) || [];
  w.thinly = function () { return dispatch(arguments); };
  w.thinly.loaded = true;
  for (var i = 0; i < queued.length; i++) dispatch(queued[i]);

  var auto = script && script.getAttribute("data-conversion");
  if (auto) conversion({ event: auto, value: script.getAttribute("data-value"), currency: script.getAttribute("data-currency") });
})(window, document);
