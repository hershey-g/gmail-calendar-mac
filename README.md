<p align="center">
  <img src="Assets/mail-icon.png" width="128" alt="Mail for Gmail icon">
  <img src="Assets/calendar-icon.png" width="128" alt="Calendar for Google icon">
</p>

<h1 align="center">Mail for Gmail + Calendar for Google</h1>

<p align="center">Two native Mac apps for the real Gmail and Google Calendar.<br>
Free, open source, and <a href="https://hersheyg.com/?ref=github">built by Hersheyg</a>.</p>

<p align="center"><a href="https://github.com/hershey-g/gmail-calendar-mac/releases/latest/download/Mail-and-Calendar-for-Google.pkg"><b>Download the installer</b></a> &nbsp;·&nbsp; macOS 14 or later, Apple silicon and Intel</p>

---

Gmail and Google Calendar in a browser tab get buried. These put each one in its own fast Mac window with a Dock icon, alerts that matter, and every Google account you use one click apart.

## What you get

**Mail for Gmail**
- Several Google accounts in one window, each staying signed in on its own. Switch with the toolbar or Cmd-1, Cmd-2...
- Dock badge with your unread inbox count
- Alerts per account: only mail Gmail marks Important, all new mail, or off. Click an alert to open that email.
- PDF and image attachments preview in a window, with Open in Preview and Download
- Calendar links in mail open in Calendar for Google

**Calendar for Google**
- Meeting reminders before each meeting (5 minutes by default, adjustable) and again when it starts
- Meetings with a Zoom link get a **Join Zoom** button. Clicking the "starting now" alert drops you straight in.
- The Dock icon shows today's date

**Both**
- Zoom links open in the Zoom app, other links in your default browser
- Updates itself from GitHub Releases. Open at login if you want.
- Closing the window keeps alerts running. Cmd-Q quits.

## Privacy

Everything runs on your Mac. You sign in directly on Google's own sign-in page, inside the app. There are no servers, no analytics and no tracking, and nothing is added to macOS Internet Accounts. Mail alerts read Gmail's own unread feed with your session. Meeting reminders read your calendar the same way the Google Calendar page does.

## Install

1. [Download the installer](https://github.com/hershey-g/gmail-calendar-mac/releases/latest/download/Mail-and-Calendar-for-Google.pkg) and open it.
2. Both apps land in Applications.
3. Open Mail for Gmail, add your account and sign in. Do the same in Calendar for Google (each app keeps its own sign-in).
4. Allow notifications when asked.

## Build it yourself

Needs Xcode command line tools (Swift 6).

```sh
./build.sh --run        # build both apps, install to ~/Applications, launch
./build.sh --release    # universal build, Developer ID signed and notarized installer in dist/
```

The code is plain AppKit + SwiftUI around `WKWebView`, about 2,000 lines with no dependencies. `Sources/IconArt.swift` draws the icons in code.

## Credits

Built by [Hersheyg](https://hersheyg.com/?ref=github). I build AI agents for businesses and share the tools I make for myself. More at [hersheyg.com/tools](https://hersheyg.com/tools?ref=github).

Not affiliated with Google. Gmail and Google Calendar are trademarks of Google LLC.

MIT License.
