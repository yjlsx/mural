# Security

This iOS fork sends translation requests directly from the device to the Base
URL configured by the device owner. API Keys are stored in the iOS Keychain and
are never written into translation history, source code or the repository.

Do not commit provider credentials, signing keys, provisioning files, real
conversation content or exported private data. Use synthetic text and redacted
diagnostics when reporting issues.

For a vulnerability, use GitHub's private vulnerability reporting when it is
available. Include the affected version, reproduction steps and impact without
including credentials or private user data.
