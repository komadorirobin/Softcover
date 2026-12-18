#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
app=build/QuoteWidgetFixture.app
mkdir -p "$app"
/usr/libexec/PlistBuddy -c 'Clear dict' "$app/Info.plist"
/usr/libexec/PlistBuddy \
  -c 'Add :CFBundleExecutable string QuoteWidgetFixture' \
  -c 'Add :CFBundleIdentifier string app.softcover.quote-widget-fixture' \
  -c 'Add :CFBundleName string QuoteWidgetFixture' \
  -c 'Add :CFBundleVersion string 1' \
  -c 'Add :CFBundleShortVersionString string 1.0' \
  -c 'Add :CFBundlePackageType string APPL' \
  -c 'Add :MinimumOSVersion string 18.5' \
  -c 'Add :UIDeviceFamily array' \
  -c 'Add :UIDeviceFamily:0 integer 1' \
  -c 'Add :UILaunchScreen dict' "$app/Info.plist"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
SDKROOT="$sdk" xcrun swiftc -target arm64-apple-ios18.5-simulator -sdk "$sdk" \
  -parse-as-library -D QUOTE_WIDGET_FIXTURE \
  ReadingProgressWidget/QuoteAppearance.swift ReadingProgressWidget/QuoteRefreshIntent.swift \
  ReadingProgressWidget/QuoteWidget.swift Tests/QuoteWidgetFixture.swift \
  -o "$app/QuoteWidgetFixture"
xcrun xcstringstool compile Localizable.xcstrings --output-directory "$app"
