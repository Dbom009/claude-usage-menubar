# Claude Usage — macOS menu bar app

Your Claude usage in the top-right, and the whole picture one click away.

```
  ● 34%  ·  W 61%  ·  F 78%  ·  3h 29m
  │  │       │         │         └ session window resets in
  │  │       │         └ Weekly — Fable
  │  │       └ Weekly — all models
  │  └ Current session
  └ session colour: coral, amber at ≥80%
```

The dot is always there — it is the session meter's own colour, and the one
thing left if you unpin everything. Extra meters carry a single-letter prefix
(`W`, `F`); the countdown is always the session's and always last. What's
pinned is up to you — see [Pinning](#pinning).

Clicking it opens a 320pt popover with all three meters, their reset times, and
a footer: settings gear, last-updated / refresh, and *Open Claude*.

The UI follows [docs/design_handoff_claude_usage_menubar](docs/design_handoff_claude_usage_menubar/README.md)
— that handoff is the source of truth for colours, type, spacing and copy.

**Unofficial, and unaffiliated with Anthropic.** It reads the credential Claude
Code already keeps in your Keychain and calls one undocumented endpoint with it.
[How it works](#how-it-works) and [Privacy](#privacy) spell out exactly what that
means; read them before you run it.

## Requirements

- **Apple Silicon Mac, macOS 14 or later.** `build.sh` targets
  `arm64-apple-macosx14.0` — there is no Intel slice.
- **Xcode Command Line Tools** (`xcode-select --install`). That supplies
  `swiftc`, `codesign`, `sips` and `iconutil`, which is the entire toolchain:
  no Xcode project, no package manager, no dependencies.
- **Claude Code, installed and signed in.** This app never authenticates and
  cannot refresh a token — it only reads the one Claude Code wrote. A machine
  that has never run `claude` has nothing for it to read.

## Build and run

```sh
./build.sh --run     # build, launch
./build.sh --demo    # build, launch with synthetic data (no network, no Keychain)
./build.sh           # build only → build/ClaudeUsage.app
```

`--demo` is the honest way to look at this before granting it anything: synthetic
buckets, no Keychain access and no network call at all.

### First run

No Dock icon (`LSUIElement`) — the app appears at the right-hand end of the menu
bar, and that is the whole UI. Quit from the gear menu (⌘Q), or
`killall ClaudeUsage`.

macOS raises **one Keychain prompt** the first time it reads the credential.
Click *Always Allow*; *Allow* re-prompts on every poll. It should not ask again
after that, which is what the signing step in `build.sh` buys — with no
codesigning identity on the machine it falls back to ad-hoc and re-prompts after
every rebuild. [Why the build is signed](#why-the-build-is-signed) covers how to
get a free identity.

### Uninstall

```sh
killall ClaudeUsage
rm -rf build/ClaudeUsage.app
rm -f ~/Library/LaunchAgents/co.steinand.claudeusage.plist    # if Start at Login was on
rm -rf ~/Library/Application\ Support/ClaudeUsage             # last snapshot
defaults delete co.steinand.claudeusage                       # settings
```

The Keychain grant is separate: *Keychain Access → login → `Claude
Code-credentials` → Access Control*, and remove ClaudeUsage from the list.

## How it works

Four moving parts and one direction of travel:

```
  Keychain                     api.anthropic.com            menu bar
  ────────                     ─────────────────            ────────
  Claude Code-credentials  →   GET /api/oauth/usage     →   ● 34% · 3h 29m
  (re-read every poll)         Authorization: Bearer …      + popover
```

1. **Read.** Each poll opens the login Keychain and reads the generic password
   under service `Claude Code-credentials` — the same item Claude Code writes —
   and takes `claudeAiOauth.accessToken` from its JSON. Fresh every time, never
   cached: Claude Code rotates that token, so a copy held in memory goes stale
   and starts 401ing. See [Credential](#credential-confirmed).
2. **Fetch.** One authenticated `GET` to `/api/oauth/usage`, over a private
   `URLSessionConfiguration.ephemeral` session that keeps the request — token
   header included — out of any on-disk cache. See
   [The URLCache trap](#the-urlcache-trap).
3. **Parse.** The response's `limits[]` becomes one bucket per rate-limit
   window: current session, weekly across all models, and a weekly cap per model
   where the plan has one. Buckets take their labels from the response, so a
   window the API adds later appears as its own bar with no code change. See
   [Response shape](#response-shape).
4. **Draw.** Pinned buckets render into the menu bar title, all of them into the
   popover with their reset times. Between polls the countdown ticks locally off
   the stored `resets_at`, so it stays right with no traffic.

Polling runs on one steady cadence — 3min while somebody could be looking, 30min
when nobody can see the menu bar — with backoff on `429` and an immediate
refresh on wake.
[Behaviour](#behaviour) has the full state machine, including what each failure
mode shows instead of an empty bar.

## Privacy

- **One host, one request.** The `GET` above is the only network call the app
  makes. No telemetry, no analytics, no crash reporting, no third parties —
  there are no dependencies to carry them.
- **The token stays on your machine.** Read from the Keychain, spent on that
  request's `Authorization` header, dropped. Never logged, never written to
  disk, never held between polls. The ephemeral session exists precisely to keep
  it out of `~/Library/Caches`.
- **What does touch disk** is two things: the last snapshot at
  `~/Library/Application Support/ClaudeUsage/last.json`, written `0600` — labels,
  percentages and reset times, no token — and your settings in `UserDefaults`.
- **Build it from source.** No releases are published and the built `.app` is
  gitignored deliberately. An app that reads your Claude credential out of the
  Keychain is exactly the sort of thing to compile from source you can read
  rather than download from a stranger. It is about 2,400 lines.

## Status

| Step | State |
| --- | --- |
| 1a — credential location and shape | **done** (Keychain, confirmed empirically) |
| 1b — usage endpoint URL and response shape | **done** (recorded 2026-08-10 against CLI 2.1.226) |
| 2 — fetcher: Keychain read, transport, persistence | done |
| 3 — 60s polling, 429 backoff, wake refresh | done |
| 4 — menu bar title and dropdown | done |
| 5 — bundle, `LSUIElement`, login item | done |
| 6 — design handoff: popover, gear menu, pins, notify, pause | done |

## Step 1 — the endpoint (recorded)

`GET https://api.anthropic.com/api/oauth/usage`

```
Authorization: Bearer <claudeAiOauth.accessToken>
Content-Type: application/json
```

That is the entire request — no beta header, confirmed against a live call.

### Re-recording it

Run Claude Code once so the token is fresh, then:

```sh
TOKEN=$(security find-generic-password -s "Claude Code-credentials" -w \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["claudeAiOauth"]["accessToken"])')

curl -s https://api.anthropic.com/api/oauth/usage \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" | python3 -m json.tool
```

**`claude --debug api` cannot do this**, and neither can grepping `cli.js`.
Both were the original plan; both are dead ends:

- The fetch logs `fetchUtilization: GET /api/oauth/usage (attempt N)` and
  `200 after N attempt(s)` — and nothing else. **The response body is never
  logged**, so no debug filter can produce it.
- The call goes through the CLI's internal OAuth client, not the `/v1/messages`
  transport that `--debug api` selects on.
- Claude Code ships as a compiled binary (`bin/claude.exe`), not `cli.js`. The
  equivalent grep is over `strings -a "$(readlink -f "$(which claude)")"`.

### Response shape

Two representations of the same data. The parser reads `limits[]`; the
top-level windows are the fallback.

```jsonc
{
  "five_hour":      { "utilization": 34.0, "resets_at": "2026-08-10T21:40:01.001924+00:00" },
  "seven_day":      { "utilization": 12.0, "resets_at": "2026-08-17T13:00:01.001950+00:00" },
  "seven_day_opus": null,        // null on this plan — not zero
  "nimbus_quill":   { … },       // codenamed buckets, meaningless here
  "limits": [
    { "kind": "session",       "percent": 34, "scope": null, "resets_at": "…" },
    { "kind": "weekly_all",    "percent": 12, "scope": null, "resets_at": "…" },
    { "kind": "weekly_scoped", "percent":  9, "resets_at": "…",
      "scope": { "model": { "id": null, "display_name": "Fable" } } }
  ]
}
```

`limits[]` wins because it is the only place the model-scoped bucket appears,
it is uniform across rows, and it carries the model's display name — so the
third bar labels itself, and a plan scoped to a different model needs no code
change.

Three things worth keeping written down:

- **`utilization` and `percent` are 0–100, not 0–1.** The status line's
  `rate_limits` object *is* 0–1. Same concept, different scale — mixing them is
  a silent 100× error.
- **`resets_at` carries six fractional digits** (`…01.001924+00:00`), which
  `ISO8601DateFormatter` rejects even with `.withFractionalSeconds`. The
  fraction is trimmed before parsing; a per-second countdown has no use for
  microseconds.
- **`null` means "no such bucket on this plan", not zero.** `seven_day_opus` is
  null here — a bar hardcoded to it would have rendered empty forever. This is
  why the third bar comes from `limits[]` rather than a fixed key.

## Credential (confirmed)

macOS login Keychain, generic password, service `Claude Code-credentials`:

```jsonc
{
  "claudeAiOauth": {
    "accessToken": "…",
    "refreshToken": "…",
    "expiresAt": 1786412928503,          // milliseconds since epoch
    "refreshTokenExpiresAt": 1788412599503,
    "scopes": [ … ],
    "subscriptionType": "…",
    "rateLimitTier": "…"
  },
  "organizationUuid": "…"
}
```

Read **fresh on every poll** and never cached in memory or written to disk —
Claude Code rotates this token, and a cached copy goes stale and 401s. Claude
Code owns refresh; this app only reads.

### The URLCache trap

That invariant was quietly false at first, and the failure is worth recording
because nothing in the code looked wrong.

`URLSession.shared` writes through a **persistent `URLCache`**, and the entry it
stores serialises the request *including its headers*. One poll was enough to
leave `Authorization: Bearer sk-ant-oat…` in cleartext in
`~/Library/Caches/co.steinand.claudeusage/Cache.db`, readable by any process
running as the user, with no Keychain prompt — the exact exposure the per-poll
Keychain read exists to prevent.

Setting `URLRequest.cachePolicy` does **not** fix it: that governs reads from
the cache, not writes to it. The session is the only place it can be fixed, so
[UsageClient.swift](Sources/UsageClient.swift) owns a private
`URLSessionConfiguration.ephemeral` session with `urlCache = nil`. Verified
after the change: no cache directory is recreated, and the token appears
nowhere under `~/Library`.

Anything that reintroduces `URLSession.shared` here reintroduces the leak.

### Why the build is signed

First run raises one Keychain prompt; click *Always Allow*. It should never ask
again — and that depends entirely on the signature, which is why `build.sh`
signs the bundle.

A Keychain ACL entry is keyed on the app's **designated requirement**. The
ad-hoc signature `swiftc` emits by default has a requirement of a bare cdhash,
so it changes with the binary, and *every code change would re-prompt*:

```
ad-hoc    before  cdhash H"2742b055…"     after  cdhash H"87f36486…"   ← re-prompts
identity  before  identifier "co.steinand.claudeusage" and anchor apple generic
                    and certificate leaf[subject.CN] = "Apple Development: …"
          after   (identical)                                          ← stays quiet
```

Signing with a real identity makes the requirement identity-based and therefore
independent of the code, so the grant survives rebuilds. This is the same shape
as Claude Code's own requirement, which is why *it* only ever asks once.

`build.sh` picks the first available codesigning identity. Override with
`SIGN_IDENTITY="..."`, or `SIGN_IDENTITY=-` to force ad-hoc.

Two things re-prompt even so, both once: switching signing identity, and the
certificate expiring (Apple Development certs last a year). A self-signed Code
Signing certificate from *Keychain Access → Certificate Assistant*, with a long
validity, avoids the annual one.

## Behaviour

**Polling.** One cadence, whatever the numbers say: **3min** while somebody could
be looking, and **30min** while nobody can see the menu bar — screen asleep,
session switched out, or display locked.

`/api/oauth/usage` is a *per-account* budget shared with every Claude Code
session on the machine, so a monitor spending a flat 40 requests an hour leaves
no headroom for the sessions doing the work — which is how a fixed 90s cadence
still collected a `429` with the account sitting at 9% of its five-hour window.
An earlier version scaled the cadence to the numbers, tightening to 90s once a
bucket passed the warn threshold; that turned out to poll hardest exactly when
the account had the least headroom to spare, so it now stays at 3min at every
level. Dormancy is *rarely*, not never: a resume signal that never arrives still
self-heals within half an hour.

On `429`, backoff 10min → 30min, recovering to the base cadence on the first
success.

**What's contributing.** Under the meters, collapsed until clicked, is the same
attribution the CLI's own `/usage` panel shows: which skills and which subagents
the window went on, over a Day or Week toggle.

None of it comes from the API. Claude Code appends every request it makes to a
JSONL transcript under `~/.claude/projects`, and those records carry
`attributionSkill` and `attributionAgent`; the scan reads them and spends no
rate-limit budget doing it, which is the point rather than a nice property. The
two tables partition the work rather than overlapping: **Skills** is main-thread
work under a skill, **Subagents** is what a subagent did, keyed by the skill
that *spawned* it where there was one — which is why a name can appear in both,
once for the skill thinking and once for the agents it started.

Rows are weighted by list price per model and token type (cache reads at a
tenth of input, 1-hour writes at double), because a rate limit is model-weighted
in the same direction even though it is not denominated in dollars. Only the
ratios are shown; an absolute total would be a number this app has no business
claiming. The scan runs on a background actor, only while the section is open,
and caches per file on `(size, mtime)` — a cold pass over a week of transcripts
is a few seconds, a warm one is milliseconds, since only the live session file
has moved. A `Retry-After` header can only push the next attempt *later* — the
ladder is the floor, an hour the ceiling — and `retryNotBefore` gates every
caller, the refresh button included. Each poll is scheduled only after the
previous one resolves, so the backoff governs the very next request rather than
the one after it. Immediate refresh on wake; the wake fetch races Wi-Fi
re-association and usually loses, so an `NWPathMonitor` refires it once the
network path is back. The footer's *refresh* control clears any backoff outside
a cool-off; **opening the popover does not** — it refreshes only if the snapshot
is over 60s old and leaves an earned backoff alone, so reopening the popover
after a `429` cannot hammer the endpoint. *Pause monitoring* stops polling
entirely and keeps the app running.

**Failure is never an empty bar.** Every error keeps the last-known snapshot and
labels it:

| Condition | Shown |
| --- | --- |
| `401` / `403` | last-known + `auth stale` — run Claude Code once to refresh |
| `429` | last-known + `rate limited`, backoff engaged — *not* dimmed: the numbers are as fresh as the last poll |
| network down | last-known + `offline` |
| data older than two polls (never under 5 min) | dimmed, with its age |
| monitoring paused | dimmed, footer reads `Paused` |

In the popover footer those all collapse to one 11pt slot: `Updated 1 min ago`
at rest, `Updating…` in flight, and `Couldn't update` in amber when the numbers
can no longer be trusted, with the specific reason on the tooltip.

**Cold start** shows a skeleton — three placeholder rows on the *same* geometry
as the real ones, so the popover is 320×255 before and after the data lands and
nothing moves when it does. It appears only when there is no snapshot *and* no
reason to think one isn't coming; with no data after a failure the popover says
`No usage data yet` instead, because a skeleton there would promise numbers that
are not on their way. In practice this is a first-run-only state: every launch
after the first draws the persisted snapshot immediately.

**Countdown** ticks locally off the stored `resets_at`, so it stays accurate
with no network traffic between polls.

**Emphasis** — one threshold, `warnAt`, default 80%. Below it a meter is coral
(`#D97757`); at or above it, amber (`#E0A33B`). That is the bar fill, and the
menu bar dot when it's the session that crossed. No red, no third tier. Each
meter carries *its own* colour rather than the title taking the worst one: the
`W`/`F` prefixes make it unambiguous which bucket is hot.

With **Notify at 80%** on, a local notification fires when a meter first crosses
— once per reset period, not once per poll.

### The appearance trap, and why the popover sidesteps it

The menu bar is translucent, so in **Light Mode over a dark wallpaper it looks
dark while the system appearance is still light**. `labelColor` resolves to
black and vanishes; a hard-coded white vanishes the other way, over a light
wallpaper. No dynamic colour tracks it — the only thing that does is AppKit
itself, which is what keeps the system's own menu extras readable.

**So the title sets no foreground colour at all** and the button paints it. This
is the one deliberate departure from the handoff, which specifies
`rgba(255,255,255,0.9)` / `0.72` — a dark-menu-bar assumption that is only true
in the mock. The design's two-level hierarchy survives as `systemGray` on the
secondary runs (prefixes, separators, countdown), which reads on either
background, and the dot keeps its exact coral/amber, which also do. `systemGray`
doubles as the degraded state: stale, auth, offline, error or paused greys the
whole title, so it can never imply the numbers are live.

**The popover has no such problem** because it pins itself to `.darkAqua` over a
`.hudWindow` vibrancy material — it is dark on a light desktop too, exactly as
designed. That is what lets everything inside use the handoff's literal
white-alpha tokens with no light-mode variant.

An earlier pass used `tertiaryLabelColor` for the prefixes — unreadable for the
same underlying reason. That colour assumes a solid control background.

### Pinning

**What's in the title** is chosen from the gear menu's *Pin in menu bar*
section, one checkable row per bucket. The default is **session only**; the
choice persists in `UserDefaults` as the *pinned* ids, so a model-scoped cap the
API adds later defaults to un-pinned rather than silently widening the title.

*Show reset countdown* adds or removes the trailing `· 3h 29m`. Unpin
everything and the dot remains on its own — still something to click, and the
handoff's answer to "what if nothing is pinned".

**Last good snapshot** persists to
`~/Library/Application Support/ClaudeUsage/last.json`, so real numbers appear at
login before the first fetch returns.

**Start at Login** writes `~/Library/LaunchAgents/co.steinand.claudeusage.plist`
and takes effect at next login. Deliberately not `SMAppService`: unsigned local
build, and a plist you can read and delete by hand is the predictable option.

## Layout

| File | Role |
| --- | --- |
| [Sources/main.swift](Sources/main.swift) | entry point, single-instance guard, `.accessory` policy |
| [Sources/Model.swift](Sources/Model.swift) | `Bucket`, `UsageSnapshot`, `Severity`, formatting |
| [Sources/Credentials.swift](Sources/Credentials.swift) | Keychain read |
| [Sources/UsageEndpoint.swift](Sources/UsageEndpoint.swift) | request + parse — the only file that knows the wire format |
| [Sources/UsageClient.swift](Sources/UsageClient.swift) | transport, error mapping, persistence, demo data |
| [Sources/Poller.swift](Sources/Poller.swift) | poll cadence, dormancy, backoff, wake refresh |
| [Sources/Preferences.swift](Sources/Preferences.swift) | `Prefs` — pins, countdown, notify, pause, threshold |
| [Sources/MenuBarController.swift](Sources/MenuBarController.swift) | status item, popover, gear menu |
| [Sources/StatusTitle.swift](Sources/StatusTitle.swift) | the menu bar title string |
| [Sources/PopoverContentView.swift](Sources/PopoverContentView.swift) | popover body — meters, attribution, footer |
| [Sources/LocalUsage.swift](Sources/LocalUsage.swift) | attribution model, model weights, day resolver |
| [Sources/TranscriptScanner.swift](Sources/TranscriptScanner.swift) | reads `~/.claude/projects`, per-file cached tallies |
| [Sources/BreakdownView.swift](Sources/BreakdownView.swift) | the collapsible "what's contributing" section |
| [Sources/MeterView.swift](Sources/MeterView.swift) | one meter section, bar, divider |
| [Sources/FooterButton.swift](Sources/FooterButton.swift) | footer control: icon, label, hover, spin |
| [Sources/Theme.swift](Sources/Theme.swift) | design tokens from the handoff |
| [Sources/Notifier.swift](Sources/Notifier.swift) | threshold notification, once per period |
| [Sources/LoginItem.swift](Sources/LoginItem.swift) | LaunchAgent toggle |

## Risks

- **The endpoint is undocumented.** It can change shape or disappear on any
  Claude Code update. Mitigation is the graceful degradation above, not
  prevention — a shape change surfaces as `error` with last-known values, never
  a crash or a wrong number.
- **Token refresh depends on Claude Code.** Don't run it for long enough and the
  bars go stale until you do.
- **Shared rate limit** with every Claude Code session on the machine — eased by
  the 3min cadence and dormancy, and absorbed by the backoff, but a busy machine
  can still collect a `429`.
- **Not an Anthropic product.** `/api/oauth/usage` is not a published API and
  carries no stability contract; nothing here is endorsed or supported by
  Anthropic. It reads your own usage with your own credential and does nothing
  else, but you are running it at your own risk.

## License

[MIT](LICENSE).
