# AI providers

Paper supports an OpenAI-compatible Chat Completions API and the isolated Codex
worker. Choose a provider in Settings > Reading & connections, enable AI, choose
features and save. None keeps AI off. Reading and saved AI results work without
any provider. Changing providers affects new requests. A running batch may finish.
Scheduled briefing email requires both AI and Briefing generation. See the
[briefing email setup](integrations.md#briefing-email).

## Activity and background controls

Open **Settings > Reading & connections > AI activity and controls** to see the
latest 100 matching requests. Filter by feature or outcome. Expand **What each
feature sends** to see which article fields it uses. Paper keeps up to 2,000
completed attempts for 30 days. Each row records the provider, model, start
time, duration, trigger, outcome and any reported input and output token counts.
The log omits article text, prompts, replies, credentials and provider diagnostics.

Set a daily limit for all background requests or for individual features. Blank
means unlimited. Zero pauses that work. The limits reset at midnight in the
quota time zone shown in Settings. Paper saves the configured server time zone
when it initializes the database. The CLI uses the same zone. Each provider attempt counts, including
errors and format retries. Paper counts each background request just before sending it, even if cancellation stops it from being sent.
A request blocked by a limit appears as **limited**
and uses no allowance. Trimming the activity log does not reset the counters.

Headline cleanup and Pulse grouping each need room for two requests per batch,
one to propose changes and one to review them. Catch-ups and automatic question
suggestions need one request each. A scheduled briefing needs two requests for
the shortlist and editor, plus one verification per news story. When news candidates
are available, Paper checks for at least three requests before starting. It
includes only as many news stories as the remaining checks can cover.
Retries also count toward the daily limit.

Headline cleanup and Pulse grouping run after sync or on a timer. After its
first completed run, Pulse waits until 40 new articles are pending, or until the
oldest has waited an hour, before it sends a grouping request. Opening a
collection can request suggested questions automatically. Choosing **New
suggestions**, asking a question and testing the connection are manual actions.
Manual requests can still run when a background limit is reached. Scheduled
mail and the internal briefing generation endpoint use the background limits.
For an external scheduler that invokes the CLI, run
`npm run briefing -- morning --scheduled`. Interactive CLI runs default to manual and noninteractive runs default to scheduled.
Pass `--manual` to identify a manual run without a terminal.

Excluded feeds and current members of excluded folders are skipped for
background AI requests. Paper checks folder membership through the same
navigation used in Settings. It skips work if it cannot resolve an excluded
folder. New suggestions, collection answers, article discussions and manual
briefings can use excluded articles. Pulse omits mixed collections and builds
the remaining collection descriptions from eligible article titles. When a scheduled briefing has
exclusions, it groups eligible articles directly and omits saved coverage and
feedback that could quote earlier sources. Saved articles and collections remain
available to read. Exclusions affect future provider requests, so previously saved catch-ups stay visible.

For an OpenAI-compatible API, enter the model's exact name and its input and
output prices in USD per million tokens. Future activity rows show an estimated
cost when the provider supplies both counts. Changing a price leaves earlier
estimates intact. Codex can report token counts, but subscription billing is
unavailable.

## OpenAI-compatible API

Select OpenAI-compatible API. Enter the base URL, API key and model names. Paper
adds `/chat/completions` to the base URL. Include `/v1` when your server uses it.
The default URL is `https://api.openai.com/v1`; all five model fields default to
`gpt-6-luna`. Change them for your provider. A model must support Chat
Completions and the feature's output format.

| Server | Example base URL | Models |
| --- | --- | --- |
| OpenAI | `https://api.openai.com/v1` | An available Chat Completions model |
| OpenRouter | `https://openrouter.ai/api/v1` | The provider's model identifier |
| Ollama | `http://localhost:11434/v1` | A model installed on that server |
| LM Studio | `http://localhost:1234/v1` | A loaded model identifier |
| vLLM | `http://localhost:8000/v1` | The served model name |
| Gemini API | `https://generativelanguage.googleapis.com/v1beta/openai` | A Gemini model identifier |

Paper has separate fields for discussion, headlines, grouping, briefing shortlist
and briefing editor. Headline writing and review use the headlines model. Grouping,
membership review and Pulse summaries use the grouping model. All batch results
pass through the same feature validation as Codex, including source IDs and evidence checks.
A new Pulse collection needs three articles from at least two publication domains
within seven days. The grouping model can reuse open collections, including quiet ones. Closed collections, and archived ones you do not follow, are not offered to it.
Paper generates catch-up summaries for active collections with at least three articles.

Pulse collection questions use the discussion model and the same feature toggle
as article discussions. Paper sends a limited set of text excerpts from the open
collection and checks each citation against the articles it sent. Opening a
collection can generate suggestions. Paper keeps a small in-memory cache keyed
by collection revision and excluded feeds. Asking for new suggestions replaces the cached set.

Test connection uses the form values without saving or enabling AI. It sends
one short request using the discussion model, without an output limit, so
reasoning models can reply. A blank key uses the saved key, or the environment
key if none was saved. It reports a fixed success or error message;
it never displays the provider's reply or error body. It does not test the other
models, JSON support or streaming. The request may incur a charge.

Leave the key blank to keep the saved value. Remove key clears it on save and
prevents fallback to an environment key. A key only goes to the origin it was
saved for. If you change the base URL's scheme, host or port, enter the key again
or remove it. Otherwise Paper rejects the change and the test. A local server without authentication
can use an empty key. Turning AI off keeps the key for later. Paper stores it in
`data/connections.json` with mode 0600, like Readwise and Kirby tokens. It is not
encrypted at rest. Settings returns only whether a key is configured and whether
it came from Settings or the environment. Protect the data directory and backups.

The API adapter runs in the main Paper server. It sends plain HTTP requests with
no tools or agent process. The key never enters the Codex worker, worker payloads
or model subprocess environment. No worker container is needed for this provider.
Paper does not log provider response bodies, authorization headers or raw network
errors. Only fixed error messages reach callers.

## Automatic Codex fallback

With Codex selected, turn on **Fall back to OpenAI-compatible API when Codex
fails** and fill in the API fieldset. If a Codex request fails, Paper retries
the same request on the API. Paper treats these failures as Codex outages:
worker errors, authentication or model access errors, timeouts, busy replies,
spawn errors, invalid replies and unknown failures. Cancelled requests, daily
background limits and oversized replies do not trigger the fallback.

After a fallback, Paper sends requests straight to the API for 15 minutes and
then tries Codex again. The cooldown lives in server memory, so a restart or
saving connection settings clears it. The activity log records the failed Codex
attempt and the API attempt separately, and each counts toward the daily limits.
A discussion that has already started streaming text does not switch providers.
Set `PAPER_AI_FALLBACK_OPENAI=true` to enable the fallback by default. Saved
settings override it.

## Local servers and network policy

Public HTTPS endpoints work by default. HTTP or private destinations require an
exact origin in the administrator's `PAPER_TRUSTED_AI_ORIGINS` environment setting.
It uses the same address checks as feeds, with a separate allowlist. Settings
cannot change this allowlist. Trust only servers you control.

For native Paper with local Ollama, add this to the private environment file:

```dotenv
PAPER_TRUSTED_AI_ORIGINS=http://localhost:11434
```

Restart Paper after changing administrator configuration. The origin includes
the scheme and port, with no path, query, credentials or wildcard. Multiple
origins use commas. A feed allowlist entry does not authorize an AI endpoint.
Paper checks all DNS answers and pins the connection to a validated address.
Redirects are rejected, including redirects within a trusted origin. Use the
server's final base URL. URLs with embedded credentials or query strings are
rejected.

Inside Docker, localhost refers to Paper's container. Use a reachable Docker
service name or host address and allow that exact origin. For a model server on
the Docker host, a private override can provide the host gateway:

```yaml
services:
  paper:
    extra_hosts:
      - host.docker.internal:host-gateway
    environment:
      PAPER_TRUSTED_AI_ORIGINS: http://host.docker.internal:11434
```

Set the base URL in Settings to `http://host.docker.internal:11434/v1`. The model
server must listen on an interface reachable from the container. Keep its port
restricted to the intended network. The main Compose file already reads API
configuration from Paper's private environment file. Do not add that file to
`paper-ai` or pass the API key through the worker's environment.

## Environment defaults

Saved Settings fields override environment defaults, including in the briefing
CLI. The following names configure the API provider:

```dotenv
PAPER_AI_PROVIDER=openai
PAPER_OPENAI_BASE_URL=https://api.openai.com/v1
PAPER_OPENAI_API_KEY=
PAPER_OPENAI_DISCUSSION_MODEL=gpt-6-luna
PAPER_OPENAI_HEADLINES_MODEL=gpt-6-luna
PAPER_OPENAI_GROUPING_MODEL=gpt-6-luna
PAPER_OPENAI_SHORTLIST_MODEL=gpt-6-luna
PAPER_OPENAI_EDITOR_MODEL=gpt-6-luna
PAPER_TRUSTED_AI_ORIGINS=
PAPER_AI_FALLBACK_OPENAI=false
```

`PAPER_AI_PROVIDER` accepts `none`, `codex` or `openai`. If omitted,
`CODEX_ENABLED=true` still selects Codex for existing installations. Existing
saved Codex switches migrate to the provider selector. New installations default
to None. Selecting Codex requires its worker and login; see the
[worker setup](integrations.md#isolated-codex-worker). API keys and Codex logins
remain separate when switching providers. Briefings use the existing
`recap/editorial-profile.md` with either provider.

The worker installs one CLI, Codex. Its pinned npm package includes native
Linux amd64 and arm64 binaries. The same worker setup works on both architectures.

## Protocol and limits

Batch requests first send `response_format: json_schema`. A 400 or 422 response
mentioning `response_format`, `json_schema`, `additionalProperties` or `schema` triggers one retry with
`response_format: json_object` and the schema in the prompt. Paper parses the
JSON and applies the existing feature validators. It does not retry in plain text
mode. Servers must support at least JSON mode. Truncated replies and refusals
fail. Existing feature retry rules still apply.

Article discussion uses SSE text deltas and requests usage in the final chunk.
If the server rejects the usage option, Paper retries once without it. Paper requires a successful stop and a completed
stream. Tool calls, refusals, truncated streams and malformed events fail.
Requests are at most 2 MiB. Responses are at most 4 MiB; discussion text is limited
to 24,000 characters. Compressed responses are rejected, and requests ask for
identity encoding. Response headers are limited to 16 KiB.

The HTTP provider has two active slots and room for 16 waiting requests. One
deadline covers queue wait, DNS, connection and body processing: 300 seconds for
batches, 120 seconds for discussions and 15 seconds for a connection test.
Cancellation removes queued requests or closes the active socket. A late DNS
result cannot start a cancelled request. Briefings retain their ten-minute
overall deadline and cancellation rules.

There is no native Anthropic Messages adapter. Use a compatible Chat Completions
endpoint when available. A Messages adapter would need a separate streaming and
structured-output protocol.
