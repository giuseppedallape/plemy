# Plemy

A native Plex music player for iPhone, iPad and Mac, designed in the spirit of Apple Music.
Built with Swift 6 and SwiftUI (iOS / iPadOS / macOS 26+, Liquid Glass).

> Plemy is not affiliated with Plex Inc.

## Structure

| Path | What |
|---|---|
| `Plemy/` | The app (one multiplatform SwiftUI target) |
| `Plemy/App` | App entry, sign-in/server state (`AppModel`), connected library (`Library`) |
| `Plemy/Player` | Playback queue on `AVQueuePlayer`, Now Playing & remote commands |
| `Plemy/Features` | Screens: onboarding, tabs, Home, Library, Search, Now Playing, Settings |
| `Plemy/Resources` | Assets and String Catalogs (English + Italian) |
| `Packages/PlexKit` | Platform-independent Plex client (plex.tv sign-in, server discovery, library API). Shared with the future watchOS app. |
| `Config/Info.plist` | Keys merged into the generated Info.plist (background audio, local network, URL scheme) |

## Running

1. Open `Plemy.xcodeproj` in Xcode 26 or later.
2. Target **Plemy** → *Signing & Capabilities* → pick your Team (a free Personal Team works; apps expire after 7 days on device).
   If the bundle ID `dev.plemy.Plemy` is taken, change it to something unique.
3. Run on an iPhone/iPad simulator, a device, or *My Mac*.

PlexKit tests: `cd Packages/PlexKit && swift test`.

## Localization

All UI strings live in `Plemy/Resources/Localizable.xcstrings`. Add a language in the project's
*Info → Localizations*, and Xcode will list every string to translate.
