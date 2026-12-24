<p align="center">
  <img src="docs/icon.png" width="104" alt="Night Conductor icon">
</p>

<h1 align="center">Night Conductor</h1>

<p align="center">
  <strong>Your weekly Claude, ChatGPT and Grok limits, when each week comes back,<br>
  and what to do with your free resets.</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B-0b0b12?logo=apple&logoColor=white" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Swift_tools-6.0-f05138?logo=swift&logoColor=white" alt="Swift tools 6.0">
  <img src="https://img.shields.io/badge/license-MIT-6a6ae6" alt="MIT License">
  <img src="https://img.shields.io/badge/menu_bar-native-34c759" alt="Native menu bar app">
</p>

<p align="center">
  <img src="docs/popover.png" width="340" alt="The Night Conductor popover in the Night Sky look: a 7-day timeline with each renewal as a moon, usage per account, and advice on free resets">
</p>
<p align="center"><em>A moon lives in your menu bar. Click it to plan your week.</em></p>

---

Claude and ChatGPT plans are weekly now. Hit the limit and you wait for the
week to come back, and that is a fixed moment: Friday at 01:59, say. Some weeks
you also get a free reset, and free resets expire.

Night Conductor is a small macOS menu bar app that plans around those moments.
For each subscription it shows how much of the week you've used, when the week
comes back, and whether you'll run out first. If you have free resets, it tells
you what to do with them.

It reads usage. It never starts or resumes a session, clicks in another app,
or redeems a reset for you. That part is always your call.

It started as a tool that resumed my Conductor sessions at night. The limits
changed, so the app did too.

## Plan useful work around your allowances

If Claude hits its limit on Tuesday, a ChatGPT allowance that renews Thursday
can help you keep working today. Night Conductor checks for usable alternatives
even when renewal is days away. If the only alternative is rising fast but a
busy hour would still leave ample room, the app can suggest a short task and
a check in 30 minutes. That suggestion never triggers a switch alert. When a
switch would not help, you may see a target for the end of the workday.

Open **Plan a work block** to compare 30 minutes, one hour, two hours or four
hours. **Typical** uses the median observed change from the latest 8 to 16
active blocks of that length on each account. **Busy** uses the higher of
the 85th percentile of those blocks and the projection from your usual or
latest busy hour. With fewer blocks, only the hourly projection is available.
The two scenarios are estimates. A possible interruption before renewal is
flagged separately. Different tasks consume
different amounts, so this is a planning estimate. The app never moves work
between models or assumes that one plan’s percentage buys the same work as
another’s.

**Working hours** start at 09:00 to 17:00 on weekdays if you have no saved
preference. Adjust them or turn them off in Settings. A Friday 02:00 renewal
can make Thursday evening the last practical time to act. Taking Friday off?
Skip that shift once in Settings. Reminders move to the previous working
shift and your normal schedule stays intact. You can undo the skip.
Overnight shifts and daylight-saving changes are supported.

Switch suggestions, block estimates and spending advice need readings from
the past hour. Older readings can still appear for reference. Missing readings
never become an assumed 0%. Turn on **Suggest a switch before an allowance
renews** in Settings for a single reminder in the last two useful hours when
one account is tight and another has room.

## What to do with a free reset

A weekly reset can restore the allowance you’ve already used. A
[Fable reset](https://support.claude.com/en/articles/17007452-what-is-a-limit-reset)
restores only the Fable portion of Claude’s weekly usage. The app keeps the
two separate and never redeems a reset.

- **Keep it** if you have at least an hour of scheduled work to use it after
  your week renews. Without working hours the planner looks for a full day.
- **Review it before work ends** if it would otherwise lapse. A Sunday expiry
  can trigger a reminder during your Friday shift. The actual expiry stays visible.
- **Use one if you need to continue** when you reach the limit and the next
  renewal is still a useful stretch of work away.

Reset reminders arrive once per grant during the last scheduled shift, or
in the final 24 hours when working hours are off.

Where the resets come from:

- **ChatGPT.** Read from your account through the official Codex app
  (`codex app-server`), each with its own expiry date. Using a
  [banked reset](https://help.openai.com/en/articles/20001498-how-resets-work-in-codex)
  can move your next renewal. Check the new date before planning another run.
- **Claude.** Optionally read the visible Usage page in the Claude desktop
  app using macOS Accessibility. Enable **Read from the Claude app**, grant
  Accessibility, then bring Claude → Settings → Usage to the front. No
  screenshots, cookies, prompts or conversations are saved. Cached reset
  inventories expire after 24 hours. A new weekly window or a drop in usage
  can invalidate the count sooner. Unknown is different from zero. Without
  the opt-in, the app links to your [usage page](https://claude.ai/settings/usage).
  When the page explicitly shows a holiday multiplier and end date, the app
  displays them alongside the reported meter without scaling it again.
- **Grok.** Grok doesn't report free resets.

## Four looks

Pick one in Settings, under Look. Same data and same advice in each.

<table>
  <tr>
    <td align="center"><img src="docs/look-nightsky.png" width="200" alt="Night Sky look"></td>
    <td align="center"><img src="docs/look-ledger.png" width="200" alt="Ledger look"></td>
    <td align="center"><img src="docs/look-dials.png" width="200" alt="Dials look"></td>
    <td align="center"><img src="docs/look-agenda.png" width="200" alt="Agenda look"></td>
  </tr>
  <tr>
    <td align="center"><strong>Night Sky</strong><br>A night gradient and a 7-day timeline, each renewal drawn as a moon.</td>
    <td align="center"><strong>Ledger</strong><br>Native macOS. Follows Light and Dark.</td>
    <td align="center"><strong>Dials</strong><br>Cream, a usage ring per account, and a "Best move now" card.</td>
    <td align="center"><strong>Agenda</strong><br>Monospace. The week's moments in time order.</td>
  </tr>
</table>

## Install

You'll need macOS 15 or newer and at least one of these, signed in:
[Claude Code](https://claude.com/claude-code) with a Claude subscription,
the ChatGPT or Codex app, or Grok Bot.

**Download:** grab the zip from the
[latest release](https://github.com/jkkorn/Night-Conductor/releases/latest),
unzip it, and drag **Night Conductor.app** into Applications. The build is not
notarized yet, so macOS blocks the first launch. Clear that once:

```bash
xattr -dr com.apple.quarantine "/Applications/Night Conductor.app"
```

Or open System Settings, go to Privacy & Security, and click Open Anyway.

**Or build from source:**

```bash
git clone https://github.com/jkkorn/Night-Conductor.git
cd Night-Conductor/NightConductor
./build-app.sh
```

Drag `dist/Night Conductor.app` into Applications and open it.

**Or with Homebrew.** Newer Homebrew asks you to trust the tap first:

```bash
brew trust jkkorn/tap
brew install --cask --no-quarantine jkkorn/tap/night-conductor
```

Then click the moon in your menu bar. The first time, allow Keychain access
(click Always Allow) so it can read your Claude usage. Notifications are
optional. Accessibility is only needed for the opt-in Claude Usage-page reader.

Launch at login is on by default. Turn it off in Settings if you prefer.

## The interface

<p align="center">
  <img src="docs/popover.png" width="330" alt="Popover: week timeline, usage per account, free resets">
  &nbsp;&nbsp;
  <img src="docs/settings.png" width="330" alt="Settings: look picker, menu bar usage, alerts, launch at login">
</p>

- **Menu bar.** A ring with the recommended account's usage, or the account
  that most needs attention. When neither applies, it shows Claude. Unknown
  readings show a question mark; old readings are dimmed.
- **Your usage.** Claude (the same numbers `/usage` shows in Claude Code),
  ChatGPT (from your account, through the Codex app) and Grok (from Grok Bot's
  cached reading). One line each with "% used" and when the week comes back,
  and a one-line summary on top. Anything that needs attention opens up with a
  plain sentence, like "At this pace you'll use it all by Wednesday at 15:00,
  about 2 days before it resets." Readings older than a day are labelled as
  old instead of forecast from.
- **Free resets.** The advice above, per account.
- **Alerts.** A notification when you're burning faster than usual (choose
  Sensitive, Balanced or Relaxed), when you're on track to run out before a
  reset, when a week resets, and before a free reset would go unused.
  Run-out warnings are limited to once per allowance window, reset reminders
  to once per grant, and fast-use warnings have a cooldown. When there are
  at least three comparable active days, busy hours are compared with the
  same time on earlier weekdays or weekends.

## Your builder profile and weekly Story

**Profile** shows 14 complete local days. See which tools were active on
the same day, which hours most often showed increases and your longest streak.
A pattern needs at least four active days. Background agents can count too.
The private pane shows the biggest increases and what happened after a meter
hit 100%. Those details never appear on the exported profile.

<p align="center">
  <img src="docs/builder-profile.png" width="270" alt="Demo builder profile with a 24-hour chart and fourteen days of activity for each tool">
</p>

**Share** opens a preview of your **My AI week** Story, sized for Instagram
(1080 × 1920). Choose **Copy image** or **Save image** when you're happy with
it. Nothing is posted or copied just by opening the preview.

The card shows observed allowance use for each account and days with recorded
increases. With enough comparable history from both weeks, it highlights a
change such as “26× my observed ChatGPT allowance use.” It compares the same
part of each calendar week, not a partial week against a full one. Until then,
it shows that your history is still taking shape.

These are **allowance percentage points**, not tokens, requests, agent counts
or productivity. One point means 1% of that plan's allowance. Refills can take
observed use above 100 points; different plans' points aren't comparable.
Missing periods and resets are not reconstructed. No prompts, account details,
project names or file paths appear on the card.

<p align="center">
  <img src="docs/weekly-recap.png" width="270" alt="Demo My AI week Story showing a qualified comparison and observed allowance use per account">
</p>
<p align="center"><em>Illustrative demo data, not someone's actual usage.</em></p>

There's also a small [Raycast](https://raycast.com) extension in
[`raycast/`](raycast/) with a menu bar command for live Claude usage.

## Good to know

- No admin password or keeping your Mac awake.
- The optional Accessibility reader examines only the focused, visible Claude
  window while Claude is in front. It retains only usage-shaped lines long
  enough to parse percentages, renewal and reset dates, reset names and any
  visible holiday multiplier and end date. Those
  parsed values and the reading time stay on this Mac. Turning the reader
  off discards its saved reading, including any read already in flight.
- Clear history removes usage samples and remembered Claude page data.
  New observations can be collected afterwards; disable the page reader to
  stop collecting page data. The app does not collect browsing history or
  screen recordings.
- Usage samples stay on your Mac for up to 21 days, capped at 8,000 samples
  per provider. The same local history powers forecasts, profiles and weekly recaps.
- Your Claude OAuth token is read from the Keychain per request. It's never
  stored or logged.
- ChatGPT is read by asking the official Codex program, which uses its own
  sign-in. Night Conductor never touches your ChatGPT login.
- Usage checks use caching, minimum polling intervals and backoff. Provider
  rate limits can still occur; the app waits before retrying.
- It checks GitHub for a newer release on launch and shows an update link in
  Settings. That check is unauthenticated and throttled.
- Not affiliated with [Conductor](https://conductor.build) or Anthropic, or
  with OpenAI or xAI. I just use them a lot.

## FAQ

**Why can't it see my Claude free resets?**
Turn on **Read from the Claude app** in Settings, allow Accessibility, and
bring Claude's **Settings → Usage** page to the front. The status in Night
Conductor explains whether permission or the page is missing. Until it reads
a complete reset inventory, the count is unknown. Turning it off forgets the
page data. Public ad-hoc-signed builds may require re-granting Accessibility
after updates.

**Can it redeem a reset for me?**
No. It tells you when, and you do it.

**The popover keeps closing on its own.**
A menu bar manager like Ice or Bartender with auto-rehide will close any open
menu bar popover when it hides. Pin Night Conductor to the always-visible
section.

## About

Made with love in Brazil by [Jonathan Korn](https://www.linkedin.com/in/jkkorn).
I first built it for [Conductor](https://conductor.build), an app I genuinely
love, because I kept hitting my limit at midnight. Then the limits went weekly,
and what I really needed was a plan for the week. If it saves yours, you can
[buy me a coffee](https://buymeacoffee.com/jkkorn).

## License

MIT. See [LICENSE](LICENSE).
