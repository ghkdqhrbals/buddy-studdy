# BuddyStudy iOS 1.3.2 release candidate

The release preserves the voice and shared-record features from 18f8ac73. It incorporates the iOS changes through fa8254ae for authored Q&A, visibility preferences, study selection, quiz confirmation and topic statistics.

## Verification on 2026-12-21

- StudyMateiOS Debug generic device build with signing disabled passed.
- StudyMateiOS on the iOS 26 simulator ran 1,176 tests with 1,163 passes, 13 skips and zero failures. The skipped cases cover optional voice, media, touch and device-specific checks. No physical iPhone was available for this release run.
- A simulator crash in notification landing was traced to a task reading an unowned AppState after the owner had gone away. The task now captures AppState for its duration. The new release-during-landing regression test passed alongside the draft preservation test.
- The App Store build selection and TestFlight notes suites passed all 16 tests. TestFlight notes were validated for Korean, English and Japanese.
- The new App Store version retained the review contact, demo account fields and 60 screenshots across 10 sets. Its release setting is automatic after approval.
- The production MCP update at 168375cf passed 43 adapter and 17 server configuration tests. Image run 50760658411 and backend deployment 50761825255 succeeded. The plugin 0.2.2 rescan reported all 29 tools published without findings.
