# App diagnostics

Open **Settings > Diagnostics** to see how Paper for iPad runs and which
features you use. The dashboard starts with the last 30 days. Choose **7 days**
or **90 days** to change the range. Open a recent report to see its MetricKit
stack. Paper groups adjacent frames from the same binary and marks its own
frames. Some reports contain only binary names and addresses.

The app sends daily event counts and timing estimates, its app and build
versions, OS version, device model, a random installation ID and Apple's
MetricKit payloads. The app sends this data only to your Paper server.
Diagnostics carry no article content, titles, URLs, feed names, search text or
highlight text. Paper keeps the raw MetricKit JSON and never logs upload bodies
or attaches request IPs to diagnostics.

**Accept app diagnostics** starts on. Turn it off to stop uploads. You can
still view reports already on the server. Paper deletes reports and usage
older than 90 days through its regular cleanup job, even while uploads are off.

## API

The [OpenAPI document](openapi.json) describes the request and response
fields. Uploads use the same authentication as other native Paper endpoints.
The owner's browser session manages the setting, or the same access as other
settings when owner login is off.

- `GET /api/status` gives the current `features.diagnostics` flag.
- `POST /api/diagnostics/reports` accepts MetricKit payloads as JSON objects and
  returns HTTP 202 with the number accepted. Retrying an identical report
  with the same installation ID, kind and receipt time keeps one copy.
- `POST /api/diagnostics/usage` accepts daily cumulative counts and timings
  and returns HTTP 202. Each upload replaces the affected days for that
  installation. Paper ignores unfamiliar event and timing names.
- While intake is off, both upload endpoints return HTTP 204. While intake is
  on, uploads larger than 2 MiB return HTTP 413.
- `GET /api/diagnostics/summary?days=30` returns the dashboard series and version
  totals. Usage buckets follow device calendar dates. Diagnostic counts use
  the UTC date on which the app received the report. An iPad ahead of UTC can
  move the end of the range one day forward.
- `GET /api/diagnostics/reports?kind=diagnostic&limit=50` returns recent
  uploads, each with a list of incidents and their stack trees. Paper caps
  how many full payloads it reads for a response. Use `includeStacks=false` for
  the full metadata list and `id` to load a single upload with its stacks.
- `GET` and `PUT /api/settings/diagnostics` read and change the
  `acceptAppDiagnostics` setting.

Paper estimates timing p50 and p90 across days or installations by weighting
the submitted percentiles by their sample counts. The same day on one
installation belongs to the app version in its latest upload.

For MetricKit launch percentiles, Paper combines histogram bucket counts and
reports the upper edge of the selected bucket. It estimates hang time per
second of foreground use from histogram midpoints when necessary. It averages
reported scroll hitch rates, takes the highest peak memory value and sums
CPU and GPU times. Metric payloads that span more than one app version
do not contribute to these highlights.
