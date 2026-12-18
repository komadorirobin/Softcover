# Softcover

A lightweight, native [Hardcover.app](https://hardcover.app) client for iOS written in Swift. 

## Features

- Browse trending books, upcoming releases, community lists, and next-in-series suggestions
- Search by title, author, or ISBN barcode, with local search history
- Manage Want to Read, Reading, Paused, Read, Did Not Finish, and Owned shelves
- Choose, reorder, and swipe between visible library shelves
- Track page, time, or percentage progress, including backdated entries
- Run persistent focus sessions with a Live Activity and Dynamic Island controls, then review or correct the session history
- Set reading deadlines and see the daily pace needed to finish on time
- View goals, streaks, activity statistics, and a genre/author Reading Atlas
- Record multiple reads, ratings, reviews, quotes, personal tags, and community tags
- Create public or private custom lists with duplicate-name protection
- Share customizable book and statistics cards
- Hide and restore unwanted book or series recommendations
- Queue progress and library changes while offline and sync them after reconnecting
- Full audiobook support with hour:minute time tracking
- Release notifications for upcoming books
- Home screen widgets for progress, goals, releases, quotes, trending books, and a random pick
- Update reading progress directly from the Currently Reading widget
- Free themes, palettes, shelf behavior, streak visibility, and date-format preferences
- Multi-language support (English & Swedish)

All reading, library, statistics, sharing, sync, and widget features are free. The optional
Supporter Pack and tips fund development; purchases never gate functional features.

## Requirements

- Xcode 27.1 or later (iOS 27.1 SDK for native iPhone Duo support)
- iOS 18.5 or later
- A [Hardcover.app](https://hardcover.app) account

## Hardcover Sign-In

Softcover uses Hardcover OAuth with Authorization Code + PKCE. Access and
rotating refresh tokens are stored in a shared iOS Keychain access group so the
app and widgets can use the same session. Existing personal API keys remain
supported as a migration/development fallback and are also stored in Keychain.

To configure a source build:

1. Create a Hardcover Developer App of type **Mobile, desktop, or CLI**.
2. Register `softcover://oauth/callback` as its callback URI and disable the
   device grant.
3. Register the scopes listed in
   `HardcoverOAuthConfiguration.scopes`.
4. Set `HARDCOVER_OAUTH_CLIENT_ID` for both the Softcover app and widget target.

Native clients do not use or ship a client secret.

## Reading tools

- **Profile → Softcover Wrapped** opens the year picker. Completed reads follow Hardcover calendar dates. Ratings count once per title. Local streaks and session time use the activity retained on this device. Choose a quote explicitly to include it in the card. The PDF contains the same single card as the preview.
- **Library → Want to Read → What should I read next?** uses the median of up to 30 recent timed reading sessions, with a manual pace option and normal-speed listening. It skips upcoming titles and unknown lengths.
- **Book details → Quotes → Add Quote** accepts one page per scan. Select lines, check the page number, then save. Text recognition runs on the device.
- **Search → Scan multiple books** appears with an empty book search. Scan successive barcodes or paste a list, review matches, and confirm the shelf. An interrupted import keeps successful additions.
- **Book details → More → Book club** starts a live SharePlay discussion. The local spoiler threshold is separate from the saved reading position. Closing the sheet keeps the discussion active. Leaving clears local discussion history.

For device testing, use a signing profile with Group Activities enabled. Check a two-device SharePlay session with readers at different percentages, camera permissions, actual ISBNs and quote recognition on a printed page. Use a separate Hardcover test account for writes.

## Building and Running

### Using Xcode

1. **Clone the repository**
   ```bash
   git clone https://github.com/komadorirobin/Softcover.git
   cd Softcover
   ```

2. **Open the project**
   ```bash
   open "Softcover.xcodeproj"
   ```
   Or simply double-click `Softcover.xcodeproj` in Finder

3. **Select your target device**
   - In Xcode, select your iPhone or iPad from the device dropdown (top toolbar)
   - Or choose "Any iOS Device" to build for physical devices
   - Or select an iOS Simulator

4. **Build and run**
   - Press `Cmd + R` or click the Play button
   - For physical devices, you'll need to:
     - Connect your device via USB or WiFi
     - Trust your development certificate on the device
     - Enable Developer Mode (Settings → Privacy & Security → Developer Mode)

5. **First launch setup**
   - When you first open the app, choose **Connect with Hardcover**
   - Approve the requested access on Hardcover
   - Softcover returns to the app and starts syncing your library and widgets

### Building from Command Line

```bash
# Build for the iPhone Duo simulator
xcodebuild -project Softcover.xcodeproj -scheme Softcover -destination 'platform=iOS Simulator,name=iPhone Duo' build

# Build for device (requires signing configuration)
xcodebuild -project Softcover.xcodeproj -scheme Softcover -destination 'generic/platform=iOS' build
```

### iPhone Duo

Build with the iOS 27.1 SDK to enable full-screen layouts and the system's vertical
navigation, toolbars, and tabs. The deployment target remains iOS 18.5; APIs introduced
in 27.1 have fallbacks for earlier versions.

- Reading uses `NavigationSplitView` to retain the selected book as columns expand
  and collapse between displays. Detail sheets are presented above the split so
  unsaved progress, review, and catalog-editing drafts survive display transitions.
- Reading sessions use `ArrangementView` on iOS 27.1 to place the timer and controls
  around the fold. Both regions scroll when vertical space is limited.
- Toolbar actions provide titles and symbols for vertical bars and overflow menus.
- Share-card previews resize with their container; exported images keep their fixed
  output resolution. Image loading and statistics exports use the local display scale.
- OAuth presents in the window containing the sign-in button.
- The barcode scanner follows camera direction and preview rotation, respects each
  safe-area edge, and keeps its scan target and instructions out of the active fold.

Run model and fold-geometry checks on Duo:

```bash
xcodebuild -project Softcover.xcodeproj -scheme Softcover \
  -destination 'platform=iOS Simulator,name=iPhone Duo' test
sh scripts/test-app-review.sh
```

For account-free UI verification, run `sh scripts/build-book-ui-fixture.sh`. Its
standalone app uses in-memory data and blocks network requests. Launch modes include
`detail`, `progress`, `audio`, `finish`, `share`, `library`, `session`, `active-session`,
`long-title`, and `large-text`.
Check closed, open, partially folded, rotated, and Split View layouts in Device Hub;
keep a progress draft open while changing poses. Live camera direction changes and
barcode recognition also need a physical-device check.

Local verification on 2026-10-25 used Xcode 27.1 and the iPhone Duo iOS 27.1
simulator. The device Release build, 13 simulator test executions, and
`scripts/test-app-review.sh` passed. Interactive checks covered both displays,
rotation, partially open layouts, accessibility text sizes, sharing, progress and
review drafts across folds, and reading-session start/pause/resume/end. Saving a
progress draft after unfolding updated both the list and the selected detail;
the sidebar editor also updated an already-open detail. Book and edition catalog
title drafts survived display changes, with discard and close controls verified.
UI fixture saves stayed in memory; physical camera switching and barcode
recognition are not certified by these simulator checks.

The catalog editor has an intercepted-network fold fixture as well: build it with
`sh scripts/build-catalog-toolbar-fixture.sh` after the regression suite, then
launch `CatalogToolbarFixture` with `split-editor`. Open the pencil from the
split detail, edit without saving, and switch displays with the editor open.

### Quote widget layout

Quote cards use explicit margins and an overlaid 44-point refresh target instead
of a separate header row. The timeline loads only the chosen book's cached,
downsampled cover; unavailable covers fall back to a book icon. Older quote
snapshots remain decodable. At accessibility text sizes the footer shows only the
title, and small-card text is capped at XXXL to avoid breaking single words.

Cover-aware snapshots use a versioned cache variant so upgrading fetches image
metadata immediately, while old quotes remain an offline last-good fallback.
Manual refresh invalidates quote metadata before WidgetKit reloads the timeline.
Cover candidates prefer the quoted edition, then the book and its default cover
edition; downloads share one eight-second budget and reject bad HTTP responses.
`QuoteCoverTests` exercises the production download/downsample/cache path on iOS
with a fail-closed, intercepted network session. Widget checks cover migration,
refresh, missing images, offline fallback, and account changes.

Book and user search share a typed search kind between the picker and response
decoder. Core checks include the lowercase wire value used by the real screen,
the reported “Ultravåld” case, and user-result hydration/order.

Build the account-free layout host with `sh scripts/build-quote-widget-fixture.sh`.
Its small/medium/large controls exercise the production card with long quotes,
cover fallbacks, light/dark themes, and accessibility text. Refresh timeline
behavior still belongs to WidgetKit, not this standalone layout host.

## Project Structure

- **Hardcover Reading Widget/** - Main iOS app
  - `ContentView.swift` - Main book list and progress tracking UI
  - `SearchBooksView.swift` - Book search functionality
  - `ApiKeySettingsView.swift` - Settings and configuration
  - `HardcoverService*.swift` - API client for Hardcover GraphQL API
  - `StatsView.swift` - Reading statistics and goals
- **ReadingProgressWidget/** - Home screen widgets
  - `ReadingProgressWidget.swift` - Main widget implementation
  - `ReadingGoalWidget.swift` - Reading goal widget

## Troubleshooting

**"Failed to build" errors:**
- Make sure you have Xcode 27.1 or later installed
- Clean build folder: Product → Clean Build Folder (Cmd + Shift + K)
- Delete DerivedData: `rm -rf ~/Library/Developer/Xcode/DerivedData`

**Code signing issues:**
- Open the project in Xcode
- Select the project in the navigator
- Go to "Signing & Capabilities" tab
- Change the Team to your Apple Developer account
- Change the Bundle Identifier to something unique

**Widget not appearing:**
- Make sure the widget extension is enabled in your build scheme
- Check that you have the correct App Group configured
- Try removing and re-adding the widget from the home screen

## Contributing

Contributions are welcome! Feel free to:
- Report bugs by opening an issue
- Suggest new features
- Submit pull requests

## License

This project is open source. Please check the LICENSE file for details.

## Acknowledgments

Built with love for the [Hardcover.app](https://hardcover.app) community.
