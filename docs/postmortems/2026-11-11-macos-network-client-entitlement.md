# 2026-11-11 macOS GUI app blocked from connecting to localhost

- **Severity**: user-facing
- **Commits**: working tree

## What happened
When running the Flutter macOS desktop app (`clients/gui`) and connecting to a local SuperAgent Hub (`http://127.0.0.1:7788` / `localhost`), the app could not connect to `localhost`.

## Root cause
`flutter create` generates `macos/Runner/DebugProfile.entitlements` with `com.apple.security.app-sandbox` and `com.apple.security.network.server` (for the Dart VM observatory), and `macos/Runner/Release.entitlements` with `com.apple.security.app-sandbox` only. Neither file includes `com.apple.security.network.client`. Under macOS App Sandbox, any process without `com.apple.security.network.client` is denied outbound socket connections—including to `127.0.0.1` or `localhost`.

Existing widget and HTTP client tests did not catch this because `flutter test` runs inside the un-sandboxed headless test runner using `MockClient` / `FakeTransport` rather than inspecting or launching the packaged macOS entitlements.

## Fix
- Added `<key>com.apple.security.network.client</key><true/>` to both `clients/gui/macos/Runner/DebugProfile.entitlements` and `clients/gui/macos/Runner/Release.entitlements`.
- Added `NSAppTransportSecurity` with `NSAllowsLocalNetworking: true` to `clients/gui/macos/Runner/Info.plist` and `clients/gui/ios/Runner/Info.plist`.
- Added `<uses-permission android:name="android.permission.INTERNET"/>` to `clients/gui/android/app/src/main/AndroidManifest.xml` (`flutter create` only includes it in `src/debug` and `src/profile`).
- Added regression test `'native platform manifests declare outbound network and local HTTP permissions'` in `clients/gui/test/widget_test.dart`, which failed before the fix and passes after.

## Related paths checked
Checked all other native client targets under `clients/gui/`:
- **macOS Release (`macos/Runner/Release.entitlements`)**: Also lacked `com.apple.security.network.client`; fixed.
- **iOS (`ios/Runner/Info.plist`)**: Added `NSAllowsLocalNetworking: true` for local network HTTP testing. (LAN Bonjour/local network prompts via `NSLocalNetworkUsageDescription` and non-local plain HTTP via `NSAllowsArbitraryLoads` / Android `usesCleartextTraffic` are left out of scope until explicitly requested.)
- **Android Release (`android/app/src/main/AndroidManifest.xml`)**: Lacked `android.permission.INTERNET`; fixed.

## Rules adopted
- Any native client target that connects to a Hub over the network must declare outbound network permissions in its platform manifests (`com.apple.security.network.client` in macOS DebugProfile & Release entitlements, `android.permission.INTERNET` in Android main manifest), verified by a manifest test (`clients/gui/`).
