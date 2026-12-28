# Android catalog and detail audit

Scope covers [issue #78](https://github.com/YunLeFun/apps.yunle.fun/issues/78) and iOS 0.2.0 build 33 (`c287fe05`). Status describes implementation. Device checks below are separate from code coverage.

## Issue #78

| Requirement | Status | Evidence and remaining checks |
| --- | --- | --- |
| Standalone Kotlin app, unchanged public API and separate host and SSO | Done | Capacitor retired in `c1d1ac07`. `CatalogRepository` loads `/v1/apps/public`. The manifest keeps `HostWebViewActivity` and `OAuthCallbackActivity` separate from `MainActivity`. |
| Compose BOM, Material 3, Lifecycle and Navigation 3 | Done | `app/build.gradle` pins BOM 2026.03.01, Lifecycle 2.10.0 and Navigation 3 1.2.1. `YunleTheme` uses blue light and dark palettes, common shapes and Material typography. Appearance defaults to the system with user overrides. |
| Stable detail identity | Fixed | `DetailRoute` stores only the ID. Host details use the ID. Public links resolve exact IDs first, then unique case-insensitive market names against the visible public feed. Missing and ambiguous links give feedback. A restored ID cannot fall through to another app's alias. |
| Search, icon, name and short description | Done | `CatalogScreen` uses Material search, category chips and a keyed lazy list. Counts reflect search and official-only filtering before category selection. Empty results offer a reset. |
| Introduction and one primary action | Fixed | `DetailScreen` places the introduction ahead of secondary actions. Guest trial, open and access checks are mutually exclusive. Unavailable apps have no launch action. Existing repository launch checks still apply. |
| Compact and expanded windows | Fixed | `MainActivity` compares root constraints with 840 dp once. The rail no longer deducts its own width before the pane decision. `ListDetailSceneStrategy` uses the same stack for selection, replacement and Back. A detail opened from the host returns directly to the host. |
| Loading, cancellation, error, retry and recreation | Verified on API 35 | `CatalogViewModel` exposes lifecycle-collected state and distinguishes cancellation from failure. The feed stays in memory. Saved state holds search, filters, list position and navigation. A cold process restored detail and search after background process reclamation. Exact scroll offset after process death still needs a device check. |
| Minimize, resume and renderer loss | Done in code | `HostSession` publishes live session state. `handleRenderProcessGone` cancels authorizations, destroys the WebView and detaches the session. `RenderProcessTerminationTest` covers visible and minimized hosts. |
| CI and device acceptance | Partial verification | `.github/workflows/android.yml` builds both debug APKs, runs JVM tests and lint, and selects fixed-catalog tests including same-session restoration, retry, rotation, keyboard, dark mode and wide layout. The live public guest smoke is opt-in locally and warning-only in CI. Manual TalkBack and full hardware-keyboard traversal remain. |

## Comparison with iOS build 33

| Area | Status | Comparison |
| --- | --- | --- |
| Catalog browsing and linking | Partial | Matches the independent official filter, category counts, name sort, reset and identity rules in iOS `CatalogView`, `CatalogBrowseResults` and `NativeLink`. Android now searches taglines and applies the iOS category aliases and built-in overrides. Legacy category names remain searchable and restored filters use the new labels. Android still ranks featured apps locally. iOS has server-backed discovery sections. |
| Detail and sharing | Partial | Both offer home actions, reviews, developer pages, sharing and access checks. Android prioritizes guest trial for #78. iOS `ApplicationDetailView` also includes a preview gallery and a dedicated download-cache entry. |
| Home, search, support | Present | Android has `HomeLookup`, `BrowsingHistory`, `SearchWidget`, backups, sync, help, reports and diagnostics. Both platforms expose scanner and manual link input. |
| Games and social | Present | Android has offline bundles, LAN QR hosting, recent rooms, sharing, friend invites, guest join, profiles and game links. See `a8007546`, `880f6d1b`, `17640ebe` and `f4becaa5`. Real accounts and multiplayer interoperability need separate validation. |
| Remote room-invite notifications | Missing | iOS `InviteNotifications.swift` handles remote registration and opens the inbox. Android has in-app invites but no corresponding push registration and delivery flow. |
| Store purchases and restoration | Missing | Android has wallet and entitlement screens. There is no Play Billing counterpart to iOS `NativeStoreKit` purchase and restoration. Payments are outside #78. |
| WebBuild | Excluded | iOS disabled the entry in `17640ebe`. No new entry is needed for parity. |

## Local verification on 2026-12-26

From `apps/android` with JDK 21 and SDK 36, the final run used the following commands. The first four-worker test executor lost its local connection. A direct JUnit run and subsequent single-worker Gradle runs passed.

```sh
export JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home
export ANDROID_HOME="$HOME/Library/Android/sdk"
./gradlew --offline --max-workers=1 testDebugUnitTest lintDebug assembleDebug assembleDebugAndroidTest compileReleaseKotlin lintVitalRelease
```

- `BUILD SUCCESSFUL in 1m 10s` and `108 actionable tasks: 18 executed, 90 up-to-date`.
- Gradle XML totals were 24 suites, 127 tests, 0 failures, 0 errors and 0 skips. Debug lint reported `0 errors, 100 warnings, 2 hints`.
- Both debug APKs, release Kotlin compilation and release vital lint passed. Release packaging requires the version code and signing environment, which were unset.

The following device commands targeted a read-only Pixel 8 API 35 instance. Use the serial of an isolated test instance when repeating them. The tests change display settings and app state.

```sh
export PATH="$ANDROID_HOME/platform-tools:$PATH"
export ANDROID_SERIAL=emulator-5582
adb install -r -t app/build/outputs/apk/debug/app-debug.apk
adb install -r -t app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
adb shell am instrument -w -r -e class 'fun.yunle.apps.CatalogSessionFlowTest#catalogSearchDetailTryMinimizeAndResumeKeepsSameSession,fun.yunle.apps.CatalogSessionFlowTest#catalogErrorRetriesAndRotationPreservesLoadedStateWithoutRefetch,fun.yunle.apps.CatalogSessionFlowTest#wideScreenTwoPaneAndDarkLargeFontAndKeyboardNavigationWork,fun.yunle.apps.CatalogSessionFlowTest#publicAppLinkSurvivesOfflineRetryAndActivityRecreation,fun.yunle.apps.RenderProcessTerminationTest' fun.yunle.apps.debug.test/androidx.test.runner.AndroidJUnitRunner
adb shell am instrument -w -r -e publicCatalogLive 1 -e class 'fun.yunle.apps.CatalogSessionFlowTest#publicCatalogOpensOneRealGuestAppReadOnly' fun.yunle.apps.debug.test/androidx.test.runner.AndroidJUnitRunner
```

- Fixed-data run returned `Time: 54.854` and `OK (6 tests)`. This covers an offline link through retry and recreation, rotation without refetch, 880 dp selection and Back, phone dark mode and large text, trial and same-session resume, and both renderer termination cases.
- Live smoke returned `Time: 21.771` and `OK (1 test)` for 云食册. This checks WebView startup and minimization.
- Separately, a launcher task searched for `cook` and opened 云食册. After Home and `adb shell am kill fun.yunle.apps.debug`, the old PID disappeared. Reopening the task cold restored the detail without a resume banner. Back restored the query. This exercised background process death without simulating memory pressure.
- The read-only instance was closed. No AVD was created or deleted.

## Remaining manual checks

- Search on a phone, scroll, open a restricted item and go back. Verify the query and scroll position. Try combined filters with no matches and reset them.
- At 880 dp select and replace a detail. Resize below 840 dp and back. Verify the same app stays selected and Back clears just the detail.
- Open a public short-name link while offline, then retry. Verify an ambiguous name never opens the wrong app.
- Repeat background process reclamation with a long scrolled result list and check the exact offset.
- Verify TalkBack reading order and state announcements, hardware keyboard traversal, large text and dark theme on compact and expanded windows.
