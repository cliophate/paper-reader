# Changelog

## Unreleased

### AI

- Codex requests can fall back to the OpenAI-compatible API. Turn it on in Settings
  or with `PAPER_AI_FALLBACK_OPENAI=true`. After a failure Paper uses the API for
  15 minutes before trying Codex again. Gemini's OpenAI-compatible endpoint works
  as a provider.
- Codex model defaults moved to `gpt-6-luna`, `gpt-6.1-terra` and `gpt-6.2-sol`.

### Pulse

- Collections close at 40 articles, or after 14 days once they go quiet for three days.
  Followed collections stay open. Point releases and betas get their own collections.
- An article you have read no longer counts as new, and unread stories rank first.
  Catch-ups skip background articles more than 14 days older than the newest one.

### Briefings

- Briefings include articles you already read from the edition window. Turn on
  **Limit briefings to unread articles only** to keep the old behavior.
- A story reported by two publishers is no longer dropped because you read one article.
  Up to two high-signal single-source reports can appear as briefs.
- Each story gets one verification request and at most one rewrite. When the AI
  provider is down, the email shows headlines and links with a notice.

### Fixed

- Articles no longer repeat the opening photo or use a body image as a video preview.
  Paper skips YouTube and Vimeo player pages when listing video attachments.

## 0.2.0-alpha.4

An alpha release with changes since [0.2.0-alpha.3](https://github.com/cliophate/paper-reader/releases/tag/v0.2.0-alpha.3).

### Reading

- Download folders, saved views, search results or selected articles for offline reading.
  Search saved copies, check missing images and set a device storage limit.
  Paper queues read status, stars and reading positions across restarts.
  Paper checks each field against the live article before replaying it.
- Save highlights and personal notes in the web reader. Search them in Highlights
  and download an article, selected annotations or everything as Markdown.
- Play podcast episodes and video attachments in the reader. Paper remembers
  your place across devices and skips media files when you save articles offline.
- Search supports phrases, alternatives, exclusions and filters for article fields,
  reading state and dates. Open **Search syntax** beside the search box for examples.
- Share reading preferences across devices, including per-feed full-text choices.
  Settings shows device overrides and keeps offline edits until Paper reconnects.

### Organizing

- Subscribe from a browser bookmarklet or share a page to Paper on Android.
  Choose the feed and folder before confirming.
- Standalone Paper fetches feed icons and keeps them in the database for both
  the web reader and Reader apps.
- Save named article views in the sidebar. Combine feeds, folders, keywords,
  authors, dates, reading time and read or star status. Views sync across devices.
- Save search queries as article rules to hide, mark read, star or send matching
  articles to a notification target. Preview matches and choose whether to apply
  a rule to the archive. Existing mute filters keep their hidden articles.
- Hide rules can match regular expressions in titles, authors, URLs and
  article text. Settings > Activity records skipped batches and disabled rules.
- Manage feeds groups possible duplicates and lets you set last-post filters in days.
  In standalone mode, review redirects and use a publisher's new feed address
  while keeping folders, articles and reading state.
- Manage feeds can set a user agent and cookie per feed, select the article
  body, remove elements, fix lazy images and strip tracking parameters. Preview
  the result on a recent article before saving.

### Pulse and briefings

- Browse Pulse collections as story threads. Preview the newest reporting
  or expand a thread to read earlier articles.
- New collections need three articles from at least two publications within a week.
  Active ranks stories covered by at least two publications in the past 72 hours
  and shows the first 25. When a story's newest article is over seven days old,
  the story moves to the archive under Quiet unless you follow it.
- Follow, mute or snooze stories in Pulse. Followed stories stay at the top of
  Active when coverage goes quiet. Muting preserves each article's read status.
  Pulse settings can apply follows and mutes to briefings.
- Mark a collection or all displayed collections in a section as read from the
  Pulse list. Undo restores the articles you marked.
- Catch-ups in expanded threads cite the articles behind each Latest and
  Background item. Paper asks for details the sources state and generates new
  summaries only for active collections with at least three articles.
- Open **Go deeper** in a thread to ask a question and see the articles behind the answer.
- Briefing emails and the library show short news items as bullets, list
  background sources separately and link to new reporting in Pulse.
- Schedule morning and evening briefings in Paper and email them through your
  SMTP relay. You can set a display name for the sender.

### Reader apps

- Standalone Reader apps can mark a feed, folder, article label or the whole reading list as read.
- Standalone Reader apps can label articles and import subscriptions from OPML.

### Integrations

- Send signed webhooks for new articles, stars and manual sends. Add ntfy or Apprise
  for push notifications and retry failed deliveries in Reading & connections.
- AI settings show recent requests, reported token usage and optional cost estimates.
  Set daily background limits and exclude feeds or folders from automatic requests.
- Save articles to Linkding, Wallabag, Readeck, Raindrop.io or Linkwarden.
  Set up a destination in Settings > Reading & connections, then press `q` in the reader.

### Setup and upgrades

- Connect FreshRSS or Miniflux on first start, or choose standalone. Test the
  connection during setup or later in Settings > Backend & data.
- Add Linux ARM64 support for the reader and Codex worker. Both use the same
  release tags as amd64. Reader archives are available for each architecture.
- In schema v34, one indexed table holds each article's read status and stars.
  The web reader, Reader apps and article cleanup all use it. Paper backs
  up the database before removing the old columns. The upgrade can take minutes
  on large databases. For timings, custom Compose health checks and rollback
  steps, see the [alpha.4 upgrade guide](docs/recovery.md#upgrade-from-020-alpha3-to-020-alpha4).

### Fixes

- Queued webhooks honor feed and folder changes, and briefings apply feed exclusions before filling their article lists.
- Paper keeps idle connections open long enough for reverse proxies such as
  Caddy to reuse them without intermittent 502 errors.
- Paper shuts down cleanly with live event streams open in browser tabs.
- Article cleanup handles deeply nested paragraphs in smaller pieces so a
  malformed article can finish importing.

## 0.2.0-alpha.3

An alpha release with changes since [0.2.0-alpha.2](https://github.com/cliophate/paper-reader/releases/tag/v0.2.0-alpha.2).

### Changes since 0.2.0-alpha.2

- Add native Miniflux support for Miniflux 2.3.2 or newer, contributed by
  [@daegalus](https://github.com/daegalus). Paper syncs articles, subscriptions,
  read state and stars through the native API. See the [Miniflux guide](docs/miniflux.md).
- Briefings show the saved selection in Paper. Marking a briefing read asks for
  confirmation in place and retains each source's status.
- Settings > Backend & data and Article cleanup explain backend ownership,
  storage and cleanup controls more clearly.

### Upgrade from 0.2.0-alpha.2

Startup migrates schema v16 to v17 and creates
`<database-path>.before-miniflux-v17`. This applies to all backends and preserves
existing identities and saved state. Stop all Paper writers and back up the full
data directory and private configuration first. Back up FreshRSS or Miniflux
separately when used. Keep the migration backup private.

Keep your existing backend and account. Switching to Miniflux requires a fresh
data directory and Miniflux 2.3.2 or newer. Rolling back the image alone does not
undo the migration. See the
[upgrade guide](docs/recovery.md#upgrade-from-020-alpha2-to-020-alpha3).

### Smaller fixes

- Pulse keeps valid collection memberships when a review excerpt is unusable.
  Only the invalid excerpt is dropped.
- `j` and `k` navigation works with Caps Lock on.
- Mobile tabs stay visible when an article restores its reading position.
- The Miniflux guide includes setup, synchronization and recovery details.
- Installation tests support Podman. The mute preview test runs faster.
- Reader API mark-all-as-read remains deferred. Clients can mark explicit IDs.
  Capy Reader needs no trailing slash on the Paper URL.

## 0.2.0-alpha.2

An alpha release with changes since [0.2.0-alpha.1](https://github.com/cliophate/paper-reader/releases/tag/v0.2.0-alpha.1).

### Changes since 0.2.0-alpha.1

- Add opt-in Google Reader API sync in standalone mode for NetNewsWire,
  Read You and Capy Reader, with revocable app passwords, CLI management and
  Reader apps settings. Manual HTTPS device checks remain necessary.
- Google Reader API mark-all-as-read is deferred. Clients can mark explicit
  article IDs as read.
- Schema v16 adds Reader API settings and sync indexes. Upgrades create
  `.before-greader-v16`. The API stays off until enabled.
- Add optional standalone article retention with auto-read overrides, separate
  read and unread limits, previews and activity summaries. Protect saved articles
  and current feed items; keep expiring identity tombstones after deletion.
- Retention respects manual unread choices after auto-read, including bulk
  actions and Undo. Auto-read records state activity and refreshes connected readers.
- Feeds in several folders use the most conservative auto-read override. Feed
  overrides still win. Retention settings show the effective limit and source.
- Deleted article links show the retention removal date for one year. Arrival
  numbers stay reserved after notices expire.
- Add independent full-text cache cleanup in both backend modes. Article cleanup
  runs in resumable batches and backs up before its first deletion.
- Schema v14 adds retention state and indexes. Upgrades create
  `.before-retention-v14`; first article deletion creates
  `.before-retention-first-delete`. See [retention](docs/retention.md).
- Optional owner login with an administrator setup code, password, passkeys,
  expiring sessions and container recovery commands. Existing installs keep
  login off until setup succeeds; authenticated proxies can remain in place.
  With login on, Paper needs a connection to open. Saved offline articles cannot
  be opened while signed out.
- Settings > Access manages credentials, sessions and revocable app passwords
  for the Reader API. App passwords are shown once and KDF-hashed.
- Schema v15 adds authentication tables and creates a private
  `.before-owner-login-v15` backup after retention reaches v14.
  Login expiry clears the browser's offline article cache and shows login.
- Keyboard shortcuts no longer fire while Ctrl, Cmd or Alt is held, so Ctrl+F
  opens the browser's Find again.
- Previous into the preceding feed or folder opens its last article instead of
  the last one on its first page. Refresh and reordering keep paging correct.
- Bulk state changes over 1,000 articles are sent in batches. The server rejects
  larger requests instead of silently changing only the first 1,000. Undo covers
  every batch.
- Headline cleanup skips old read articles again. Its seven-day cutoff compared
  milliseconds with seconds.
- Mute filters use the same Unicode matching for previews and ingestion.
  Previews check the newest articles in the selected feed first and say
  "At least" when limited. New filters return immediately and show "Matching..."
  until the background scan finishes, and the reader refreshes when it does.
  Existing filters gain missing matches after startup, and interrupted scans
  resume after restart.
- Discussions show the configured AI provider and model.

### Upgrade from 0.2.0-alpha.1

Startup migrates schema v13 to v16, creating a backup before each migration.
Back up the full data directory and private configuration first. Login and the
Reader API stay off until enabled. See the
[upgrade guide](docs/recovery.md#upgrade-from-020-alpha1-to-020-alpha2).

## 0.2.0-alpha.1

An alpha release with changes since [0.1.0](https://github.com/cliophate/paper-reader/releases/tag/v0.1.0).
Adds standalone feed controls and an OpenAI-compatible API provider through
[#64](https://github.com/cliophate/paper-reader/pull/64) and
[#65](https://github.com/cliophate/paper-reader/pull/65).

### Changes since 0.1.0

- Standalone feed settings show the last successful check, next scheduled check,
  errors, consecutive failures and publisher retry delays. Check a feed or folder
  now, with deduplication, bounded concurrency and a one-minute cooldown.
- Set a global check interval from 5 to 1440 minutes and optional per-feed
  overrides. Manual checks preserve Retry-After, conditional requests and the
  network policy. FreshRSS keeps managing its own checks.
- The standalone reader's Reload articles button reloads stored articles without
  checking upstream. Feed settings explain the separate Check now action.
- Schema v13 saves intervals, Retry-After and cooldown state. Upgrades create
  `<database-path>.before-feed-checks-v13` before migration. Existing schedules,
  validators and leases are preserved. See [feed scheduling](docs/feed-scheduling.md).
- Add an OpenAI-compatible API provider for discussions, headlines, Pulse
  grouping and briefings. Settings includes per-feature models, a private API
  key field and a connection test. Codex remains available through its worker.
- Require administrator-approved origins for local AI servers. API requests
  share the feed address policy, reject redirects and enforce time and size
  limits. Batch requests support JSON mode when JSON schema is unavailable. A saved key
  only goes to its own origin, and model defaults are `gpt-6-luna`.

### Upgrade from 0.1.0

Startup migrates the database to schema v13 after creating
`<database-path>.before-feed-checks-v13`. Back up the full data directory and
private configuration first. Update to `v0.2.0-alpha.1`, then pull and recreate
the runtime and optional AI worker. No configuration change is needed.
Existing Codex installations keep using Codex. See the
[upgrade guide](docs/recovery.md#upgrade-from-010-to-020-alpha1).

## 0.1.0

Paper's first stable release closes the 0.1 Stable milestone. This is still a
0.1 release for single-user installations, with no built-in login. Keep Paper
on loopback or use an [authenticated HTTPS proxy](docs/access.md).

### Changes since alpha.4

[#62](https://github.com/cliophate/paper-reader/pull/62) fixes the iPad reader:

- Bottom tabs have more padding and at least 44px touch targets. The layout
  follows the visible viewport as browser controls change its height.
- Headers and tabs use opaque backgrounds. Controls return without fading or
  sliding text over the article.
- Article navigation no longer fades or slides the incoming document. A
  boundary gesture stops scrolling before opening the next article, and
  cancelled gestures respect reduced-motion preferences.
- Home-screen apps on iOS and iPadOS keep header controls below the system's
  top-edge blur, with a shorter header row. Settings and discussions respect
  the same top inset.

### What 0.1 Stable delivered

The alpha releases already recorded the changes below in detail:

- Standalone mode stores feeds, articles, search and reading state locally,
  with scheduled collection, feed discovery, flat folders and OPML import/export.
  FreshRSS remains supported as an alternative backend.
- Security work for #46, #47 and #48 shipped through
  [#54](https://github.com/cliophate/paper-reader/pull/54),
  [#55](https://github.com/cliophate/paper-reader/pull/55),
  [#56](https://github.com/cliophate/paper-reader/pull/56) and
  [#60](https://github.com/cliophate/paper-reader/pull/60). It adds Host validation,
  framing protection, destination checks and limits on outbound fetches, and
  isolation of AI execution from Paper's data and secrets.
- The optional Codex worker runs in a separate container over an authenticated
  Unix socket, without Paper's data mount or network. OpenCode support was removed.
- [#58](https://github.com/cliophate/paper-reader/pull/58) adds short, readable
  reader links, with legacy links, direct navigation and offline routes supported.

### Upgrade from alpha.4

Schema v12 is unchanged. Upgrading from 0.1.0-alpha.4 needs no database migration
or new configuration. Back up the data and private configuration, update to
`v0.1.0`, and pull and recreate the runtime and optional AI worker. Keep the same
backend and account. See the [upgrade guide](docs/recovery.md#upgrade-from-alpha4-to-010).
Earlier alphas still need the schema, AI worker and proxy upgrade steps documented
below and in [recovery](docs/recovery.md#upgrade-from-earlier-alphas).

## 0.1.0-alpha.4

Changes since [0.1.0-alpha.3](https://github.com/cliophate/paper-reader/releases/tag/v0.1.0-alpha.3).

### Reader links and layout

Reader links now use short paths such as `/feed/12/the-verge/a/48213`.
Old query-string links still work and update to the new form. Feed and folder
renames correct the visible slug without changing standalone link numbers.
Direct navigation, refresh and saved offline articles support the new paths.
See [reader routes](docs/reader-routes.md).

On phones and tablets, hiding the reader controls no longer changes the article
layout or makes it jump. Saved reading positions adjust while fonts load, until
you start scrolling. Reader actions stay visible in narrow panes, and story
options have a separate keyboard-accessible button. Feed names have more room
in sidebar edit mode. Excerpts keep spaces between paragraphs, and unread
loaded counts use the matching total.

### Feed recovery and reading state

Feed management lists failing feeds under Needs attention. Unread-only mode
hides feeds and folders with nothing unread, including feeds whose last update
failed. Failed collection passes retry with backoff instead of stopping collection.

Paper accepts JSON Feed and repairs specific publisher XML mistakes within
bounded limits. Unfinished XML sections fail without repeated scans of the
remaining input. Feed URL repair preserves the subscription and its reading
history. FreshRSS repair uses the optional helper described in
[integrations](docs/integrations.md#freshrss-helpers).

Reused publisher GUIDs no longer cause distinct articles to overwrite each other.
Atom entries can use their updated date when the published date is absent.
Undated articles sort by first fetch, and feed titles replace URL placeholders
without overwriting custom names. Newsletter and MacRumors cleanup improved,
and untitled image posts get readable titles.

FreshRSS searches limit upstream pages per request and return a continuation.
Reading an existing FreshRSS article no longer overwrites its saved body with
an empty remote response. OPML creates a subscription and its folders together.
Concurrent database writers wait briefly instead of failing immediately with
"database is locked".

### Security and request limits

Paper validates the Host header to block DNS rebinding and prevents other sites
from framing it. Proxies must preserve the original Host header. Set `PUBLIC_URL`
to the URL you use, including its hostname and port. A mismatch returns HTTP 421;
`X-Forwarded-Host` is not trusted. Loopback hosts remain allowed. See
[remote access](docs/access.md).

Article, social avatar and X-thread fetches check destinations and redirects,
limit response sizes, and block private network access except for explicitly
trusted origins where supported. Avatar warnings no longer log full feed URLs.
Full-text extraction allows four active requests; excess requests return a
retryable HTTP 503. Disconnected requests cancel their fetches. The Docker
runtime uses Node 24.22.3, and the optional Caddy proxy image is pinned by digest.

### Isolated AI worker

AI runs in a second container, `paper-ai`, reached through an authenticated Unix
socket. The worker has no Paper data mount or Paper environment file and shares
no network with Paper. It runs without root privileges, with a read-only root
filesystem. Batch runs disable the same tools as discussions. The worker provides
filesystem isolation for CLI tools that configuration alone cannot remove.

Two model runs execute at once, with up to 16 requests waiting. Busy requests
return a retry message. Logs contain failure categories and request IDs without
prompts or model output. Concurrent requests for the same briefing share one
run within a Paper process. Cancellation reaches queued and running work, and
briefing generation has a ten-minute overall deadline.

OpenCode support was removed. Briefings and collections now use Codex only.
Old `OPENCODE_*` variables are ignored with a startup notice. Saved OpenCode-only
settings stay off until you configure and enable Codex.

### Upgrade actions

- Stop Paper and every briefing command. Back up the full data directory,
  private configuration and AI login directory. Back up FreshRSS separately
  when used. Alpha.4 uses schema v12, which adds `link_numbers`. Startup creates
  and validates `paper.sqlite.before-link-numbers-v12` before migrating an
  existing database. An image rollback does not undo this migration. Restore
  the matching pre-upgrade database backup for a downgrade. See
  [backup and restore](docs/recovery.md).
- For AI installs, run `sh scripts/setup.sh --ai-worker-secret` to add
  `PAPER_AI_WORKER_SECRET`. Keep the Codex login in `ai-auth/codex` and match
  `PAPER_UID:PAPER_GID` to its non-root owner. Use the updated AI Compose override
  to pull and recreate both `paper` and `paper-ai`. Remove old Paper-side AI
  image overrides, auth mounts and local CLI settings. Follow the full
  [AI upgrade steps](docs/integrations.md#upgrade-an-existing-ai-installation).
  Without the worker, AI stays unavailable; reading and saved AI results remain.
- OpenCode-only installs must configure Codex and enable it in Settings. The
  old OpenCode auth directory is no longer mounted, but Paper does not delete it.
- Preserve the Host header in your proxy and match `PUBLIC_URL` to the hostname
  and port you use before restarting.
- Set briefing automation timeouts to at least 660 seconds, including n8n HTTP
  requests, to allow the ten-minute generation deadline to finish.

The offline FreshRSS migration tool was removed. FreshRSS mode remains available.
Keep the backend and account that own your database. Changing configuration alone
cannot transfer it. Start new installations as standalone.

### Installation and limits

The [quick start](README.md#quick-start) uses the alpha.4 runtime image. Runtime
and AI images target Linux amd64. The release workflow publishes both images
and a runtime archive with a SHA-256 checksum for the pull helper's fallback.
The archive does not contain the AI worker image.

Paper remains an early single-user alpha with no built-in login. Keep its port
on loopback or use an [authenticated HTTPS proxy](docs/access.md). AI, Readwise
Reader and Kirby remain optional. Folders are flat, and OPML transfers
subscriptions, not article history or settings. Offline browser copies are not
server backups. Identity conflicts still have no dedicated resolution UI.

### Known alpha issues

These follow-ups remain open:

- [#33](https://github.com/cliophate/paper-reader/issues/33): clearer refresh controls.
- [#34](https://github.com/cliophate/paper-reader/issues/34): iPad bottom padding.
- [#35](https://github.com/cliophate/paper-reader/issues/35): header blur report, unconfirmed.
- [#36](https://github.com/cliophate/paper-reader/issues/36): article-transition flicker.

## 0.1.0-alpha.3

Changes since [0.1.0-alpha.2](https://github.com/cliophate/paper-reader/releases/tag/v0.1.0-alpha.2).

### Standalone reading

Paper can run without FreshRSS. New setup selects `PAPER_BACKEND=standalone`
and stores subscriptions, articles and read/star state locally. Search works
immediately, and active feeds fetch automatically with persistent schedules,
conditional HTTP requests and retry backoff. The default successful-fetch interval
is 15 minutes, subject to `Retry-After`; failures use backoff. The scheduler polls
for due work every second. Refresh runs due feeds only, without forcing a fetch
of every feed. RSS, Atom and RDF feeds are supported.

FreshRSS remains available with `PAPER_BACKEND=freshrss`. Existing configuration
that omits `PAPER_BACKEND` keeps FreshRSS behavior. AI, Readwise Reader and Kirby
remain optional; the standard reader needs none of their credentials.

### Feed and folder management

The sidebar **+** menu offers Add feed and, in standalone mode, New folder.
The **Edit feeds** pencil reveals drag grips, selection checkboxes and row options.
Changes save immediately; **Done** exits edit mode. Grips support pointer, touch
and keyboard use. Row options support feed rename, move and confirmed unsubscribe.
Standalone also supports empty folders, folder rename, merge, removal and ordering,
feed ordering and multiple folder memberships. Menus, keyboard controls, touch controls
and drag targets use the operations supported by the selected backend. Unsubscribe
retains article history. FreshRSS exposes its supported feed operations and keeps
its upstream folder order.

Website discovery finds advertised feeds and lets you preview a selection. OPML
import previews subscriptions, folder mappings and identity conflicts before
applying; export preserves subscription identity hints for a later import into
the same backend. Repeated imports preserve existing subscriptions when reused.
See [discovery and OPML](docs/subscription-tools.md) and
[folder organization](docs/organization.md).

### Stable identity and state

Article and subscription IDs survive renames, moves, content refreshes and
restarts. Feed ingestion preserves reading state, first arrival, progress and
saved references. Matching uses publisher IDs scoped to a backend and subscription;
ambiguous matches never merge histories silently. Standalone state updates commit
with their activity records, and revision checks reject stale conditional edits
and undo. See [article identity and state](docs/article-identity.md).

### Reader fixes

Articles with missing or invalid publication dates render without crashing.
Source navigation ignores stale responses, cancels abandoned loads and reloads
when a browser restores the page. Pending mark-read, undo and bulk-preview
responses no longer replace a newer reader selection. Next/previous navigation
can continue across feeds as well as folders. Source loading also works when
optional browser abort helpers are unavailable. These fixes do not resolve the
separate viewport-jump and transition-flicker reports listed below.

### Collection and search responsiveness

Feed refreshes update the full-text index through stable indexed row IDs instead
of scanning the article corpus for every changed item. Common-term search uses
indexed metadata and row-ID lookups while preserving complete result snapshots,
ranking and pagination. Slow local searches run in a separate worker so reading
and state updates can continue. Search admits one active request and eight waiting
requests; excess requests receive a retryable HTTP 503 response. Broad searches
still cost more as their result sets grow.

Article cleanup uses structural source ranges instead of repeated regex scans
for video enclosures, hero blocks, syndication footers and broken image links.
The sanitizer still runs after cleanup. Malformed unclosed elements no longer
borrow a closing tag from unrelated content. Synthetic regressions cover the
known CPU stalls and health responsiveness during collection. This does not
guarantee a fixed processing time for arbitrary HTML sizes or nesting depths.

### Upgrade and offline migration

Alpha.3 uses database schema 11. Stop Paper and every briefing command before
upgrading, and back up the entire data directory and private configuration.
Startup creates a consistent pre-upgrade database backup, but that does not
replace backups of settings, secrets, AI logins or FreshRSS. Downgrading requires
the older image's matching database backup. Follow [backup and restore](docs/recovery.md).

A fresh standalone installation is the normal alpha path. Moving an existing
FreshRSS snapshot is advanced and experimental, using an offline preview/apply
process with reviewed backups and identity evidence. It uses the last completed
local import and state reconciliation, leaves FreshRSS untouched and excludes
later remote edits. It preserves article and subscription IDs, reading state, folder memberships,
progress, discussions and briefings. Configuration changes alone cannot transfer
ownership.

Publisher identity mappings require explicit reviewed evidence. URL or date
similarity cannot establish equivalence. When publisher IDs are unknown, the
first standalone collection can import historical copies as new unread articles.
This can inflate the inbox substantially while the original rows retain their
read states. Preserving those rows does not prevent duplicates or preserve the
overall unread count. Preview does not predict every future duplicate. There is
no general public cleanup tool for this backlog.

Unsafe endpoints need an explicit pause decision, and folder naming conflicts
need reviewed replacements. Interrupted migration blocks normal startup until
recovery completes.

Rollback requires its own preview digest and explicit loss acknowledgement. It
backs up later standalone work before restoring the original snapshot and private
settings. Restore the original FreshRSS configuration before restarting. Later
standalone edits stay in the backup; there is no reverse sync or merge into
FreshRSS. Keep original and post-activation backups. Follow the
[offline migration guide](https://github.com/cliophate/paper-reader/blob/v0.1.0-alpha.3/docs/backend-migration.md).

### Installation and limits

The [quick start](README.md#quick-start) uses the pinned alpha.3 runtime image.
Both runtime and optional AI images target Linux amd64. The runtime image has a
release archive and SHA-256 checksum for the pull helper's registry fallback.
Source builds remain supported. AI still requires a separate image and CLI login;
release checks do not make live provider calls.

Paper remains an early single-user alpha with no built-in login. Keep its port
on loopback or use an [authenticated HTTPS proxy](docs/access.md). Saved tokens,
generated secrets, reading data and backups are private material.

Folders are flat. Nested OPML groups need reviewed flat-folder mappings, and
imports can partly succeed with results per subscription. OPML transfers
subscriptions, not articles, reading state or connection settings. Discovery and
collection block private network destinations unless an operator allows an exact
trusted origin. Offline browser copies are device-local reading copies, not a
server backup or a durable queue of FreshRSS writes. Identity conflicts still
have no dedicated resolution UI.

### Known alpha issues

These follow-ups remain open; the reader fixes above do not close them.

- [#32](https://github.com/cliophate/paper-reader/issues/32): readable URLs.
- [#33](https://github.com/cliophate/paper-reader/issues/33): clearer refresh controls.
- [#34](https://github.com/cliophate/paper-reader/issues/34): iPad bottom padding.
- [#35](https://github.com/cliophate/paper-reader/issues/35): header blur report, unconfirmed.
- [#36](https://github.com/cliophate/paper-reader/issues/36): article-transition flicker.
- [#37](https://github.com/cliophate/paper-reader/issues/37): viewport jump when marking read and scrolling.
