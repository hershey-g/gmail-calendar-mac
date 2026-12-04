# Mailroom for iPhone

The real Gmail, Google Calendar and Outlook web apps on iPhone, one account per sign-in, with real-time alerts for
new Primary mail. Personal build, installed through TestFlight. Setup: [SETUP.md](SETUP.md).

## What it does

- **Accounts kept apart.** Each account gets its own `WKWebsiteDataStore`, so the work Gmail and every other account are signed in separately and never share cookies. Label, reorder (Settings > Edit) and remove accounts. Removing one wipes its data on the phone.
- **A slim native bar** at the bottom: the account menu on the left, a Mail / Calendar switch, Settings. Every web view stays loaded, so switching is instant. Pull down to refresh.
- **Primary-only alerts** through your own push server. Title is the sender, subtitle the account label, body the subject. Tap one to open that conversation. The app badge is the Primary unread count across accounts with alerts on.
- **Links go where they should.** Zoom and Teams open their apps. Other web links open in an in-app Safari sheet. Gmail's `google.com/url?q=` wrappers are unwrapped; Outlook Safe Links open as they are so Defender still checks them. Only `mailto`, `tel`, `sms`, `facetime`, `webcal`, Zoom and Teams links can leave the app, and only from a tap or from the mail app itself, never from an ad frame.
- **Attachments** open in Quick Look, with its share button for Files, AirDrop and the rest.

## How alerts work

```
Gmail users.watch -> Pub/Sub -> Worker /pubsub -> history.list -> APNs -> iPhone
```

The Worker in [`../push`](../push) is a Cloudflare Worker with a D1 database. For each connected account it keeps an
AES-GCM encrypted refresh token for the `gmail.metadata` scope (no message bodies), renews the Gmail watch daily,
and on each Pub/Sub push (OIDC token checked against Google's keys and your service account) looks at messages added
since the last history id. A message alerts when it is in INBOX, UNREAD and CATEGORY_PERSONAL. Each message id alerts once.

The phone pairs with a one-time code (`npm run pair-code`), which it trades for a device secret kept in the Keychain.
"Connect alerts" opens Google's consent page in `ASWebAuthenticationSession`; the server checks that the Google account
that signed in is the one you asked for.

Outlook accounts work in the app but don't get push alerts.

## Notes

- **Gmail's "get the app" page.** iPhone browsers sometimes get a page pushing the Gmail (or Calendar, or Outlook) app first. A small script taps the "use the web version" style button when it finds one (`WebConfig.skipAppInterstitial`). If Google changes the wording it does nothing and you tap through once by hand. App Store and `googlegmail:` links from those pages are blocked.
- **Opening a conversation from an alert** uses Gmail mobile web's hash route `#cv/priority/%5Esmartlabel_personal/<threadId>` (`WebPane.threadHash`). If Gmail ignores it you land on the inbox.
- **Sign-in** uses Safari's user agent so Google and Microsoft treat it as Safari. Passkeys and security keys may not work inside the app; use another method on Google's page if so.

## Build

```sh
brew install xcodegen
cd ios && xcodegen && open Mailroom.xcodeproj
```

iOS 17, SwiftUI with WKWebView, no dependencies. Swift 5 mode with strict concurrency checks on.

| File | What's in it |
|---|---|
| `Mailroom/Model.swift` | Accounts, per-account data stores, which pane is showing, alert taps |
| `Mailroom/WebPane.swift` | The web views: user agent, scripts, link rules, popups |
| `Mailroom/Links.swift` | Host matching, scheme allowlist, Zoom and Teams, redirect unwrapping |
| `Mailroom/Attachments.swift` | Downloads to Quick Look |
| `Mailroom/PushClient.swift` | Pairing, registration, Connect alerts |
| `Mailroom/ShellView.swift`, `SettingsView.swift` | The UI |

Built by [Hersheyg](https://hersheyg.com/?ref=mailroom-ios).
