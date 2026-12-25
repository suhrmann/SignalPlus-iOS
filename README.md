# Signal+

Signal+ is an unofficial fork of [Signal iOS](https://github.com/signalapp/Signal-iOS) that adds Siri and CarPlay messaging and push notifications through your own server. It is not affiliated with or endorsed by Signal Messenger, uses the regular Signal service and is meant for sideloading onto your own devices.

## Siri & CarPlay

- **Siri messaging** through a SiriKit Intents extension (`SignalSiri`): read new messages aloud, dictate replies and new messages to existing chats and groups, mark messages as read, and start calls. For example: “Read my new messages in Signal Plus”, “Send a message to Alex with Signal Plus”, “Call Alex with Signal Plus”.
- **CarPlay** has three tabs with round profile pictures:
  - **Chats**: “New Message” and “Unread Messages”, then your chats (pinned first) with unread count, date and mute state. Selecting a row hands over to Siri, which reads the chat aloud and offers to reply.
  - **Calls**: Siri's “call someone” row, then recent one-to-one calls; selecting one calls back.
  - **Pinned**: the chats pinned in the app.

  New messages appear in CarPlay as notifications, which Siri can announce. Listing Signal+ in CarPlay requires the `com.apple.developer.carplay-communication` entitlement, which Apple grants on request.
- **Settings → Siri & CarPlay** shows Siri access, example commands and the CarPlay entitlement status (English, German). Debug builds add diagnostics under Settings → Internal; Siri and CarPlay log to the debug log.
- Siri respects the notification content setting (name and/or message hidden).

## Push notifications

Signal's servers only push to Signal's own app. Signal+ gets pushes through [Signal+ Push](https://github.com/suhrmann/SignalPlus-Push), a server you run yourself (MollySocket plus an APNs gateway):

1. Run the server with your APNs key, see its README.
2. In Signal+ open **Settings → Push Server**, enter the server address and registration token, and turn on push notifications.

Signal+ then links an extra device “Signal+ Push” to your account. The server watches it for new messages and wakes the app, which fetches and shows them as usual. The server can't read your messages, but it learns when you receive them. Without push, new messages arrive while the app runs, through background refresh, or when you ask Siri.

**Limitations**

- Siri and push notifications require a paid Apple Developer account.
- Read receipts from your other devices (e.g. Signal Desktop) also wake the app; it then finds no new message and shows nothing.
- The Siri extension doesn't handle calls.

## Install by sideloading (AltStore, SideStore)

Each release has an unsigned IPA, which your sideloading tool signs with your own Apple ID.

**With a source (updates included):** in AltStore or SideStore, open *Sources*, tap **+** and add

```
https://github.com/suhrmann/SignalPlus-iOS/releases/latest/download/source.json
```

then install Signal+ from that source.

**Without a source:** download `SignalPlus.ipa` from the [latest release](https://github.com/suhrmann/SignalPlus-iOS/releases/latest) and open it with AltStore, SideStore or Sideloadly.

What works depends on the Apple ID that signs the app:

| | Free Apple ID | Paid developer account |
|---|---|---|
| Signal (chats, calls, linked devices) | ✓ | ✓ |
| Siri | – | ✓ |
| Push notifications | – | with your own [Signal+ Push](https://github.com/suhrmann/SignalPlus-Push) gateway and APNs key |
| CarPlay | – | – (Apple grants the entitlement per account) |

- **Free Apple IDs** must re-sign every 7 days (AltStore and SideStore refresh automatically when they can reach their helper). The app and its three extensions need 4 App IDs; free accounts get 10 per week.
- The tool changes the bundle ID. Refreshing keeps your data; installing with a different tool or Apple ID installs a separate app, which you then register or link again.

**How releases are built:** every version tag (`<signal-version>-plus.<yyyymmdd>`) starts the GitHub Actions workflow [`signalplus-sideload.yml`](.github/workflows/signalplus-sideload.yml). It builds the unsigned IPA (neutral bundle ID `io.github.signalplus.signal`, no team, checked for personal data) and publishes the release with `SignalPlus.ipa`, `icon.png` and `source.json`.

**Building**

Follow [BUILDING.md](BUILDING.md), then set your own team and bundle ID prefix in `Config/User.xcconfig` (gitignored, see `Config/User.xcconfig.sample`):

```
DEVELOPMENT_TEAM = ABCDE12345
SIGNAL_BUNDLEID_PREFIX = com.example
```

Enable SiriKit for the app's App ID. iOS registers Siri extensions only on installation, so delete and reinstall the app after updating from a build without them.

---

# Signal iOS

Signal is a free and open source messaging app for simple private communication with friends.

[![Available on the App Store](https://signal.org/external/images/app-store-download-badge.svg)](https://apps.apple.com/app/id874139669)

Also available on [Android](https://github.com/signalapp/signal-android) and [Desktop](https://github.com/signalapp/signal-desktop).

## Questions?

For troubleshooting and questions, please visit our [support center](https://support.signal.org/) or [unofficial community forum](https://community.signalusers.org/).

## Contributing Bug Reports

The best way to submit a bug report or support request is [via the Support Center](https://support.signal.org/hc/requests/new). Signal iOS doesn't collect any analytics or telemetry, and we rely on your feedback to help us troubleshoot and fix problems when something isn't working correctly.

## Contributing Code

Instructions for how to configure your development environment and build Signal iOS can be found in [BUILDING.md](https://github.com/signalapp/Signal-iOS/blob/main/BUILDING.md). We also recommend reading the [contribution guidelines](https://github.com/signalapp/Signal-iOS/blob/main/CONTRIBUTING.md).

## Contributing Ideas

Have something you want to say about Signal Foundation projects or want to be part of the conversation? Get involved in the [community forum](https://community.signalusers.org).

## Cryptography Notice

This distribution includes cryptographic software. The country in which you currently reside may have restrictions on the import, possession, use, and/or re-export to another country, of encryption software.
BEFORE using any encryption software, please check your country's laws, regulations and policies concerning the import, possession, or use, and re-export of encryption software, to see if this is permitted.
See <http://www.wassenaar.org/> for more information.

The U.S. Government Department of Commerce, Bureau of Industry and Security (BIS), has classified this software as Export Commodity Control Number (ECCN) 5D002.C.1, which includes information security software using or performing cryptographic functions with asymmetric algorithms.
The form and manner of this distribution makes it eligible for export under the License Exception ENC Technology Software Unrestricted (TSU) exception (see the BIS Export Administration Regulations, Section 740.13) for both object code and source code.

## License

Copyright 2013-2026 Signal Messenger, LLC

Licensed under the GNU AGPLv3: https://www.gnu.org/licenses/agpl-3.0.html

_Apple and the Apple logo are trademarks of Apple Inc., registered in the U.S. and other countries. App Store is a service mark of Apple Inc., registered in the U.S. and other countries._
