# Mural iOS fork instructions

This checkout is intentionally iOS-only. Do not add Android, backend, account,
payment or hosted-service code unless the user explicitly changes the scope.

The app talks directly to the API endpoint configured by the device owner. Never
commit an API key, provider credential, signing secret or local signing file.
Keep API keys in the iOS Keychain and keep translation history local to the app.

Before reporting completion, run the strongest available checks. On Windows,
report that Swift/Xcode and real-device verification were unavailable instead of
claiming an iOS build passed. On macOS, run the Swift package tests, regenerate
the Xcode project after file changes, build the simulator target, and perform a
real-device microphone/API check when speech behavior changes.
