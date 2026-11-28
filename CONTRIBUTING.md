# Contributing to Mural

Mural is a local-first iOS translation app. Changes should preserve the simple voice workflow, keep API credentials in Keychain, and keep translation history on the device.

This local fork targets iOS only. For a bug, describe the expected result, what happened, and how to reproduce it. Include the app version, iOS version, language and audio route when relevant. Remove personal conversation content from logs and screenshots. Never post an API key, authentication token or learning export in an issue.

Before a substantial feature, open an issue describing the problem and proposed behavior. Small fixes can go straight to a pull request.

1. Follow the [iPhone](docs/run-on-iphone.md) setup guide, or use a simulator.
2. Make a focused change and keep the Chinese interface copy consistent.
3. Run `swift test --package-path apps/ios` and the relevant native checks in [the build guide](docs/build-and-test.md). Changes to speech behavior need a real-device check; report when that check was unavailable.
4. If your change touches configuration or request behavior, add focused Swift regression tests. There is no Android or backend parity requirement in this fork.
5. Describe the user-visible change, how you verified it, and any remaining limitations in your pull request.

Keep credentials and machine-specific signing settings out of commits. Update the project generator when adding app resources or project settings.

Report security vulnerabilities through the [private process](SECURITY.md). By contributing code you have the right to share, you agree to make it available under the project’s [MIT License](LICENSE).
