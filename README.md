<p align="center">
  <img src="docs/icon.png" width="128" alt="Calendar Clock icon">
</p>

<h1 align="center">Calendar Clock</h1>

<p align="center">
  A tiny menu bar calendar for macOS, with a clock that shows the seconds.
</p>

<p align="center">
  <img src="docs/calendar.png" width="640" alt="Calendar Clock open below its menu bar icon: the menu bar clock shows 12:19, the drop-down shows 12:19:17 above this month's calendar">
</p>

<p align="center">
  <a href="https://github.com/tobyadams87/calendar-clock/releases/latest"><b>⬇︎ Download Calendar Clock</b></a> for Apple Silicon Macs · <a href="#install">How to install</a>
</p>

## Why I made it

There were two small things I wanted from my Mac that it just doesn't do:

1. **A calendar in the menu bar.** Click the clock on Windows and a calendar pops up; it's been that way for many versions. macOS still has no calendar that drops down from the menu bar.
2. **Seconds when I want them.** The macOS menu bar clock can show seconds all the time or not at all. I wanted a clean menu bar with no seconds ticking away, but the seconds there the moment I wanted them.

Calendar Clock does both in one click. Click its icon and you get this month's calendar, with a live clock showing the seconds right at the top. Click away and it's gone.

It suits me perfectly, and I hope someone else finds it useful too.

## Features

- **Live clock with seconds** at the top of the drop-down, with the full date beneath.
- **Month calendar** with today highlighted and weekends dimmed. The week starts on your Mac's first weekday.
- **Click a day** to open it in the Calendar app in Day view.
- **Jump anywhere fast**: click the month name for a month picker, then click the year for a 12-year picker.
- **‹ • ›** to step through months; the dot takes you back to today.
- **Choice of menu bar icon**: the app icon, an outline version of it, a calendar, a calendar with today's date, or just the date ("27" or "Fri 27").
- **Liquid Glass** drop-down on macOS 26 and later.
- **Hide the Protection Override indicator** (macOS 27.3 and later, off by default): see [below](#hiding-the-protection-override-indicator).
- **Open at Login** from the ⋯ menu.

<p align="center">
  <img src="docs/month-chooser.png" width="410" alt="The month picker">
  &nbsp;
  <img src="docs/menu-bar-icons.png" width="410" alt="The menu bar icon styles">
</p>

## Hiding the Protection Override indicator

From macOS 27.3, a Live Activity appears when an app with **System & App Protection Override** permission reads your screen or controls other apps. Turn that off for an app and macOS shows a menu bar icon instead. **⋯ → Protection Indicator** lets you choose:

- **Show**: macOS's normal behaviour (the default). The feature is completely off: none of its code runs, so it adds nothing to memory or CPU use.
- **Menu Bar Icon Only**: no Live Activity, just the small icon.
- **Hide**: neither.

**Apply To** limits this to apps you trust, so anything else still shows an indicator.

Think before hiding it for every app: it's how macOS tells you that something, including an AI tool, is reading your screen or controlling other apps. System Settings → Privacy & Security still lists which apps have permission.

The first time, macOS may ask you to allow access to two settings files; just click **Allow** for each. Calendar Clock changes only the indicator's own entries in them, and **Show** puts them back. There's no background log watching or polling: the app is woken only when macOS changes the indicator. The first time each app uses Protection Override, its Live Activity can show for about 10 seconds, until macOS saves which app it is; after that it stays hidden. Don't use this alongside Disbar or another app that hides the indicator, as they would change the same settings. [Vorssaint](https://github.com/vorssaint/vorssaint-utils) has [a similar option proposed](https://github.com/vorssaint/vorssaint-utils/pull/5429); if you use that instead, choose **Show** here.

## Lightweight by design

Calendar Clock is two Swift files built with plain AppKit, without SwiftUI:

- It uses about **12 MB** of memory at rest and about **18 MB** after use.
- It uses **0% CPU** while closed. The clock only ticks while the drop-down is open, and the drop-down is built when you click and thrown away when it closes.
- It has no editable text fields and no system menus, both of which load frameworks that never unload. Custom views are drawn on the CPU and handed to the system as finished images, so the app never sets up its own GPU pipeline.

## Requirements

- An Apple Silicon Mac
- macOS 14 or later (developed and tested on macOS 27; Liquid Glass needs macOS 26 or later)

## Install

### Download (easiest)

1. Download the **CalendarClock .dmg** file from the [latest release](https://github.com/tobyadams87/calendar-clock/releases/latest).
2. Open it and drag **Calendar Clock** into **Applications**.
3. Open Calendar Clock from Applications. The first time, macOS says it can't check the app for malicious software. That's because it isn't signed with a paid Apple Developer account, not because anything is wrong with it. To allow it once:
   - Click **Done** on the warning.
   - Go to **System Settings → Privacy & Security**, scroll down to the message about Calendar Clock and click **Open Anyway**.
   - Confirm with your password or Touch ID.

After that it opens normally. Its icon appears in the menu bar; choose **⋯ → Open at Login** to have it start with your Mac.

<details>
<summary>Prefer Terminal?</summary>

After dragging it into Applications, this removes the "downloaded from the internet" flag so the warning doesn't appear:

```bash
xattr -dr com.apple.quarantine "/Applications/Calendar Clock.app"
```
</details>

### Build it yourself

If you'd rather build from the source, you only need Apple's free Command Line Tools (full Xcode isn't needed):

```bash
xcode-select --install        # only if you don't have the Command Line Tools yet
git clone https://github.com/tobyadams87/calendar-clock.git
cd calendar-clock
zsh build.sh
```

`build.sh` compiles the app, installs it as `~/Applications/Calendar Clock.app` and launches it. Because you built it on your own Mac, it opens without any warning. To update, run `git pull` and `zsh build.sh` again; your settings and permissions are kept.

`zsh build.sh release` makes the downloadable disk image in `dist/`.

## Permissions

The first time you click a day, macOS asks two things:

1. **Control "Calendar"**, so the app can tell Calendar which day to show.
2. **Calendars access (write-only)**. Calendar requires this before it will accept the request.

Calendar Clock never reads, creates or changes your events. If you'd rather not allow these, everything else still works, and clicking a day just opens Calendar.

## Uninstall

If you hid the Protection Override indicator, set **⋯ → Protection Indicator** back to **Show** first. Turn off **⋯ → Open at Login**, quit the app (**⋯ → Quit Calendar Clock**), then move **Calendar Clock** to the Bin from Applications (or from `~/Applications` if you built it yourself).

## Credits

Inspired by Menu Bar Calendar, which I used before writing this. Calendar Clock is an independent project, not affiliated with it, and shares none of its code or artwork.

Hiding the Protection Override indicator is based on [Disbar](https://github.com/stuible/disbar) by Josh Stuible, which worked out how to do it (MIT, see [LICENSE-Disbar](LICENSE-Disbar)).

## Licence

[MIT](LICENSE) © 2026 Toby Adams
