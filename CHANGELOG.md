# Changelog

All notable changes to Night Conductor. Dates are when the release was cut.

## 1.3.0 (unreleased)

- Preview a private, 1080 × 1920 "My AI week" Story before copying or saving.
  Show observed allowance changes and earned week-over-week comparisons;
  missing history stays explicit, and no prompts or account details are shared.
- Keep up to 21 days of bounded local usage history for comparable calendar
  weeks. Reject gaps, renewals and invalid observations when counting changes.
- Verify release bundle metadata, ZIP contents and Homebrew checksums with
  executable checks. Signed releases must also pass signature, stapled-ticket
  and Gatekeeper verification before packaging completes.
- Recommend shifting suitable work to an account whose unused weekly allowance
  renews soon, while preserving a more constrained account. The menu bar follows
  the recommendation; all four looks show the same advice.
- Optional working days/hours set practical use-by times and schedule-aware pace
  forecasts. Exact provider renewal and grant-expiry dates remain visible.
- Keep visible advice useful when working late: within two hours of renewal or
  a confirmed reset's expiry, use the exact deadline even after scheduled work
  has ended. This does not add after-hours notifications.
- Read Claude's visible Usage page only with opt-in Accessibility permission.
  Keep parsed usage/reset values locally, expire reset inventories after a day,
  distinguish unknown from confirmed zero, and discard pending reads on opt-out.
- Guard forecasts and alerts against old, signed-out, future-dated or renewed
  readings; avoid false burn spikes after sleep and repeated warning delivery.
- Bound reader output and child lifetimes, validate JSON numbers and timestamps,
  and recover from clock corrections without stranding account updates.
- Clear history also clears derived forecasts and the history used for recaps.
- Correct unknown-state wording, accessibility labels, update-check failures,
  and reset visibility across looks. Screenshot renders never change preferences.

## 1.2.0

Night Conductor is now a reset planner. It reads your weekly usage and your
free resets, and tells you what to do with them. It no longer resumes anything.

### Changed
- **A planner for the week.** For each subscription (Claude, ChatGPT, Grok):
  how much of the week is used, when it comes back, and whether you'll run out
  first.
- **Advice on free resets, from one rule:** a free reset is worth exactly what
  you've used when you redeem it. So the app says one of: keep it; spend the
  rest of the week, then redeem before it lapses (with about how much a day);
  use it when you run out; use it now (near the limit); or, at the limit with
  days to wait, a reset gets you going.
- A reset that expires within 3.5 days after the week renews counts as this
  week's, since it would lapse before the new week is half used.
- The app needs one permission now: Keychain access, to read Claude usage.

### Added
- **ChatGPT free resets with their expiry dates**, read from your account
  through the official Codex app (`codex app-server`, `account/rateLimits/read`).
- For Claude, an honest note: Anthropic only shows free resets inside its own
  apps, so Night Conductor can't read them. A link to claude.ai/settings/usage
  instead. It never redeems a reset for you, on any account.
- **Four looks**, chosen in Settings under Look, with the same data and advice
  in each:
  - Night Sky: a night gradient and a 7-day timeline, each renewal as a moon.
  - Ledger: native macOS, follows Light and Dark.
  - Dials: cream, countdown rings and a "Best move now" card.
  - Agenda: monospace, the week's moments in time order.
- "Remind me the day before a free reset would go unused" alert. Sent once per
  reset. The other alerts stay: burning faster than usual, run out before a
  reset, and week reset.

### Removed
- **Auto-resume, completely.** The app no longer resumes Conductor, Claude
  desktop or terminal sessions, and no longer reads their session databases.
- The Accessibility permission and its setup card, keep-awake, the weekly
  `pmset` wake (and its admin password prompt), and the stalled-sessions list.
- The "Resume at reset" switch, its stop line, the Resume now button and the
  "Resumed N stalled sessions" notification.
- The Python CLI (`autoconduct`) and the Raycast resume command. The Raycast
  menu bar usage command stays.

## 1.1.0

Rebuilt around the weekly limit. Claude and ChatGPT plans are weekly-only now,
so a session stalled on the limit can't run until the week resets, at whatever
hour that is. The night window was guarding the wrong moment.

### Changed
- **Resume at reset replaces the night watch.** Stalled sessions resume at any
  hour once the week has room: under your stop line (90% by default) and not
  ahead of the week's pace. At the limit it waits and says when the reset is.
- **The Mac is kept awake only around a reset that work is waiting for** (the
  last 30 minutes before it, or while resuming is possible), not all night.
- **The optional firmware wake follows Claude's reset**: weekly, a few minutes
  before it. Settings notices when a free reset has moved your week.
- Caps are per day (10 resumes, 3 per session) instead of per night.
- At 100% a card now says "At the weekly limit. It comes back Saturday 03:13",
  instead of advice to ease off.
- Claude's 20x plan is labelled "Ultra", as Claude itself labels it.
- ChatGPT usage is read from your account (so cloud runs count), with local
  Codex logs only as a fallback.

### Added
- **Resets card**: every account's next reset, soonest first, with a
  countdown; the next one is also in the menu header.
- **Honest free resets**: ChatGPT's real count from your account. For Claude,
  a plain note that Anthropic only shows them inside Claude, with a link.
  Night Conductor does not impersonate Claude Code to read them, and never
  redeems a reset for you.
- "Tell me when a week resets" notification (on by default, once per reset).
- One "Resumed N stalled sessions" notification when a run of unattended
  resumes finishes, replacing the morning summary.
- Share card shows "My AI week": usage per subscription.
- Premium coat, motion, accessibility and security hardening from the
  Skillstore layers (see the 1.0.15 work on this branch).

### Removed
- Watch hours, morning protection and the 5-hour controls, "Resume around the
  clock", per-session pins, resume pace, and the Activity panel (one line under
  the stalled list now shows the last resume).

### Fixed
- Popover unreadable in Light mode.
- Stalled-session scan took 85s every 30s on a large Conductor database; now
  0.04s.

## 1.0.14

### Added
- Your usage across Claude, ChatGPT and Grok. ChatGPT's weekly Codex limit is
  read from Codex's own session logs, Grok's from the reading Grok Bot caches
  on disk, so neither needs a login or a network call. Each account shows its
  own app icon, plan ("Max 20x", "Pro"), "% used" and reset time.
- A one-line summary on top ("All three on track."), with accounts that are
  fine collapsed to a single line and anything that needs attention opened up
  with a plain sentence about where the week is heading.
- Alerts: "burning faster than usual" (Sensitive, Balanced or Relaxed) and "on
  track to run out before reset". Each fires once, then stays quiet. The setup
  checklist now asks for notification permission up front.
- The menu bar shows whichever account needs attention, not just Claude.
- When Claude is nearly used up with days left, a link to claude.ai's usage page
  for its free limit resets (Night Conductor can't see or use those itself).

### Changed
- Weekly-only limits. Claude and ChatGPT dropped the 5-hour window (the usage
  API now returns it as null). The app no longer shows a misleading "0%" 5-hour
  meter, and the 5-hour ceiling and morning protection only apply to plans that
  still have that window.
- One wording everywhere: every percentage says "used".
- A run-out warning needs a projected shortfall of at least a day; anything
  closer reads "On track, but close" instead of a false alarm.
- Readings older than a day are labelled as out of date and never forecast from
  or alerted on.
- Plainer copy, labelled Settings and Activity buttons, larger small text; the
  credits and the share card moved into Settings.
- The app is signed with the hardened runtime even for ad-hoc builds.

### Security
- Headless resumes only run for a session id that is a real UUID (so it can never
  be read as a `claude` flag) in a project folder under your home folder: never
  your home folder itself, a hidden folder like `~/.ssh`, or `~/Library`. A
  terminal transcript must also sit in the folder Claude Code would have filed
  it under. Applies to the app and the Python CLI.
- The update link only ever opens this repo's GitHub releases.

## 1.0.13

### Added
- A weekly allowance bar for a per-model cap. If your plan scopes a model
  separately (Fable has its own weekly allowance), the popover shows a third
  meter for it beside the 5-hour and weekly budgets, read live from the usage API.

### Changed
- The night sky respects Reduce Motion. With that accessibility setting on, the
  drifting mesh and twinkling stars settle to a calm static frame.

## 1.0.12

### Fixed
- Arming and disarming the watch is snappy again. The toggle used to animate the
  whole header (the mesh-gradient sky and the moon's shadow blur) for a third of
  a second on every flip, which felt sluggish. The moon's glow now varies by
  opacity instead of animating the expensive blur radius.

## 1.0.11

### Changed
- A design pass on the setup card. The first-run "Finish setup" and the urgent
  "Action needed" states now lead with a clear icon, highlight the one manual
  step left to do (a dashed amber marker on it), and wash the whole card amber
  when a session is actually blocked, so the thing that needs you stands out
  without shouting.

## 1.0.10

### Added
- The morning summary now tells you where to look. When a session was resumed in
  the background (which lands the work in your workspace but never updates the
  host app's chat), it says to check your workspace diffs, not the chat, so a
  working night stops looking like a broken one. The Activity panel says the same.

### Fixed
- A missing permission can no longer hide. If a Claude app (Cowork) session is
  stalled and cannot be resumed because Accessibility is off, the setup card
  re-raises even if you dismissed it, names how many sessions are blocked, and
  will not let you dismiss it back into silence until the permission is granted.

## 1.0.9

### Added
- A first-run "Finish setup" card in the popover. Most setup is automatic now,
  so it mainly guides the one manual step, granting Accessibility, and explains
  that without it resumes still run but in the background instead of inside
  Conductor. It hides once granted, or you can dismiss it.

### Fixed
- The morning summary is no longer lost when the Mac was asleep or the app was
  not running at the exact moment the watch window closed. It is now caught up
  on the next launch, still at most once per night.

## 1.0.8

### Added
- Proof of why the watch did not resume anything. The app already computes a
  live reason every tick (an expired sign-in, stale usage, and so on) but it
  only ever lived on screen in the moment. It is now recorded durably, and the
  Activity panel shows the biggest blocker from the last 24 hours, for example
  "Held 6h 40m: Claude sign-in expired." Silent on a normal night.

## 1.0.7

### Added
- Launch at login is on by default now, so a restart never leaves the watch
  silently not running (turn it off in Settings if you prefer). This was the
  most common reason it looked like nothing happened: the app simply was not up.
- Proof that it is working. The Activity panel now shows, for the last 24 hours,
  whether it is keeping your Mac awake right now and how long it kept it awake,
  alongside how many sessions it resumed.

### Changed
- Honest wording on the nightly wake: it can wake your Mac from sleep, but it
  cannot turn on a Mac that is fully shut down (no app can, especially on Apple
  silicon).

## 1.0.6

### Added
- The Activity panel now shows your durable resume history (what was resumed
  and when), read from the same store as the weekly stat. It previously showed
  only the current session's log, so it looked empty after a relaunch even when
  the watch had been resuming all night. Resumes that landed inside the app
  (chat in sync) are tagged "in app"; the rest ran in the background.
- The version number now shows in the app, in the popover footer.

### Fixed
- Per-session resume cool-down. After a session is resumed it is not retried
  for about ten minutes, so the auto loop can't pile inference onto a session
  that is still rate-limited (for example when a background resume doesn't clear
  the host's stalled flag right away).
- The usage check is now throttled before the first reading too. When you were
  signed out or already rate-limited (so no reading had loaded yet), rapidly
  opening the menu could fire one usage call per open; it is now floored and
  backed off like every other call, so the app cannot add to a rate limit.
- Steadier stall detection. A stalled session is no longer missed because a
  file read landed mid-character or the transcript was very large, and a
  session whose timestamp can't be read is left alone instead of being treated
  as brand new (which could resume something you abandoned days ago).
  Timezone-less timestamps now parse correctly.
- Finding the claude command line tool now times out, so an unusually slow
  shell startup can't stall a resume.

## 1.0.5

### Added
- "Resume around the clock" toggle. When on, the watch resumes whenever there's
  budget (not just the night window) and keeps the Mac awake while armed, so it
  is ready to resume the moment your limit resets, any time of day. Off by
  default; best when you're plugged in.

### Fixed
- "Resume now" stopped after the first session that resumed inside Conductor or
  the Claude app (once Accessibility was granted), so the rest were left stalled.
  A manual resume now goes through the whole list. An auto pass still resumes one
  per tick to spread the night's work.

## 1.0.4

### Added
- A configurable resume pace. A slider in Settings sets how often the night
  watch attempts a resume (5 to 20 minutes, jittered), so you can spread the
  night's work out as much as you like.

## 1.0.3

### Added
- Cool-down before retrying a transient server rate-limit. The app already
  recognized the "Server is temporarily limiting requests (not your usage
  limit)" error; now the auto loop waits 5 minutes before retrying such a
  session, so it never bounces straight back into the same limit.

### Fixed
- The terminal-session scanner could miss an older stalled session when a
  newer, active session existed in the same directory. It now keeps the newest
  STALLED transcript per directory, not merely the newest.
- Floored the rate of usage-endpoint calls so rapid opening of the popover
  while rate-limited cannot fire one request per open.

## 1.0.2

### Added
- Check for updates. The app reads the latest GitHub release on launch and
  shows "Update available" with a download link in Settings, plus a manual
  "Check for updates" button. Unauthenticated and throttled, so it cannot
  rate-limit GitHub.

### Changed
- An expired Claude sign-in is now surfaced ("Open Claude Code or Conductor to
  refresh") instead of silently holding on a stale reading. It never refreshes
  or writes the token, so it cannot disturb Claude Code's own sign-in.
- Removed em dashes from all in-app copy.

## 1.0.1

### Fixed
- The app could hold overnight on a stale usage reading. After a rate-limit
  backoff it kept showing an old "you're maxed" value and refused to resume
  even when the limit had reset. A stale reading now always refreshes.

## 1.0.0

Initial public release. A macOS menu bar app that resumes stalled
Conductor / Claude desktop / terminal sessions while you sleep, gated by your
live 5-hour and weekly usage, with morning protection and per-night caps.
