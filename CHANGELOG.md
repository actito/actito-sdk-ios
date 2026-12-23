# CHANGELOG

## Upcoming release

- Add `trackerId` prop to `ActitoNotification` and `ActitoInAppMessage`
- Reset the inbox badge on unlaunch without a network request
- Skip the inbox sync during launch when the inbox is disabled
- Fix Card In-App Message dimensions for landscape orientations in large screens
- Fix Fullscreen In-App Message gradient update when rotating device  
- Fix In-App Message presentation view hierarchy
- Fix callback action Liquid Glass UI when action requests keyboard and camera
- Fix action replies sending an empty message
- Fix notification center not being cleared on unlaunch when the inbox module is not used
- Fix duplicated presentation events for URL, Web View, Video and Pass notifications
- Report `didPresentNotification` for Web View and Video notifications after their content loads
- Fix `didFinishPresentingNotification` being reported while a notification is covered by an action
- Report failures when a URL scheme notification, or an app, browser or telephone action, cannot open its URL
- Report failures when a callback action is missing camera, microphone or photo library permissions

## 5.3.0

- Bump minimum deployment target to iOS 15 for XCode 27 compatibility
- Fix Expo framework detection

## 5.2.0

- Add framework detection
- Add new Pass notification type (`re.notifica.notification.Pass`)
- Add integration with Qualifio SDK
- Fix preferred language update when only region or language value is changed

## 5.1.0

- Skipped to get version parity with the Android SDK. 

## 5.0.0

Prior to upgrading to v5.x, consult the [Migration Guide](./MIGRATION.md), which outlines all necessary changes and procedures to ensure a smooth migration.

**Important changes since v4.x:**

- Align with Swift 6 and its Strict Concurrency requirements
- Most of the public implementation is now `@MainActor`-isolated
- Sendable data models
- Improved UI for iOS 26
- Improved network request retry mechanism
- Changed the default `presentationOptions` to `[.banner, .badge, .sound]`
- Offload PKPass loading to the background
- Crash reporting is deprecated and disabled by default. We recommend using another solution to collect crash analytics.
- Add required referrer for embedded YouTube videos
- Add an option to enable reader mode in the in-app browser notification UI
- Fix APNS token registration race condition

## 5.0.0-beta.2

- Add required referrer for embedded YouTube videos
- Add an option to enable reader mode in the in-app browser notification UI
- Fix APNS token registration race condition

## 5.0.0-beta.1

- Align with Swift 6 and its Strict Concurrency requirements
- Most of the public implementation is now `@MainActor`-isolated
- Sendable data models
- Improved UI for iOS 26
- Improved network request retry mechanism
- Changed the default `presentationOptions` to `[.banner, .badge, .sound]`
- Offload PKPass loading to the background
- Crash reporting is deprecated and disabled by default. We recommend using another solution to collect crash analytics.

Prior to upgrading to v5.x, consult the [Migration Guide](./MIGRATION.md), which outlines all necessary changes and procedures to ensure a smooth migration.
