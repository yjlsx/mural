# Multi-Speaker Realtime Translation Implementation Plan

> Status: superseded draft, not an executable or completed plan. Provider discovery in `docs/realtime-provider-research.md` contradicts the generic wire contract and automatic participant ID assumptions. The replacement design is `docs/superpowers/specs/2026-10-02-soniox-multi-speaker-design.md`; the user confirmed continuation after its design review, and its replacement implementation plan now awaits review. This historical plan has NOT been updated to match it. Native tests belong in `apps/ios/AppTests`, not `App`; they require a concrete simulator destination, not the generic build destination. Do not execute the tasks or commit commands below. Existing checkboxes are not completion evidence.

> Replacement: `docs/superpowers/plans/2026-10-02-soniox-multi-speaker-implementation.md`. The user has continued after reviewing the replacement design; the new implementation plan awaits review. This historical plan remains superseded.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Add a configurable 2–6 speaker continuous translation mode to the Chinese iOS Mural app without regressing single-speaker translation, text translation, custom translation API settings, or system voice playback.

**Architecture:** Add a Core-only protocol model and bounded WebSocket event decoder first. Add an App-layer audio transport that owns microphone/WebSocket lifecycle and emits finalized speaker events. Add a session coordinator that maps finalized events to cancellable translation requests and a FIFO speech queue, then expose it through a dedicated SwiftUI mode and persisted settings. Add a native `MuralTests` XCTest bundle for App-layer fakes; this is a unit-test target, not a UI test target. The transport accepts the specified generic JSON contract; provider-specific authentication remains the device owner's configurable Keychain/API concern.

**Tech Stack:** Swift 6, SwiftUI, AVFoundation, Speech, URLSessionWebSocketTask, Security Keychain, Swift Package Manager, XCTest.

**Spec:** `docs/superpowers/specs/2026-10-02-multi-speaker-realtime-translation-design.md`

## Global Constraints

- The repository remains iOS-only; do not restore Android, backend, account, payment, or hosted-service code.
- Existing single-speaker live translation, text translation, translation Base URL/model/API Key, voice settings, and local history remain available.
- The first multi-speaker version supports two to six configured participants and requires explicit source languages; `自动识别` is not valid for a participant.
- Realtime provider events use `speaker_id`, `event_id`, `text`, and `is_final` semantics; partial events are never translated or persisted.
- API Keys stay in Keychain. A realtime credential, if configured separately, must use a separate Keychain account and never enter exports or logs.
- Remote HTTP is rejected; HTTPS and local/private development HTTP are allowed by the existing URL validation policy.
- No third-party source dependency or neural diarization model is added to the app.
- Windows verification is limited to Python/project/static checks; Swift tests, Simulator builds, and microphone checks run on macOS/Xcode CI or a real iPhone.

## Review Focus

- A disconnected or malformed WebSocket event must not crash the session and must preserve already finalized turns; covered by `RealtimeEventDecoderTests` malformed/oversized/disconnect cases.
- A repeated `event_id` or late translation response must not duplicate or overwrite a newer turn; covered by `SpeakerSessionTests` deduplication and generation tests.
- A partial event must update only the live caption and must never create a history or speech item; covered by `RealtimeEventDecoderTests` partial/final assembly.
- Two to six participants must route source and receiver languages/voices correctly, and same-language participants must be rejected; covered by `TwoPersonRoutingTests` and participant validation tests.
- Audio output must be serialized and must not be reinterpreted as user input; covered by `SpeechQueueTests` ordering/cancellation and the device audio interruption checklist.

### Task 1: Core Participant and Realtime Event Contracts

**Files:**
- Modify: `apps/ios/Core/TranslationModels.swift`
- Create: `apps/ios/Core/RealtimeEvents.swift`
- Test: `apps/ios/Tests/TwoPersonRoutingTests.swift`
- Create: `apps/ios/Tests/RealtimeEventDecoderTests.swift`

**Interfaces:**
- `ParticipantConfiguration: Codable, Equatable, Identifiable, Sendable` with `id`, `displayName`, `language`, `voiceIdentifier`, and `rate`.
- `RealtimeEvent: Equatable, Sendable` with `eventID`, `speakerID`, `kind` (`delta` or `final`), `text`, and optional `language`.
- `RealtimeEventDecoder` with `mutating func decode(_ data: Data) throws -> RealtimeEvent?` and bounded JSON/text validation.
- `MultiSpeakerPreferences` with two-to-six participant validation and provider model/base URL fields.

- [ ] **Step 1: Write failing tests**

```swift
func testFinalEventDecodesConfiguredFields() throws {
    var decoder = RealtimeEventDecoder()
    let data = Data(#"{"type":"transcript.final","event_id":"evt-1","speaker_id":"speaker_2","language":"日语","text":"こんにちは"}"#.utf8)
    XCTAssertEqual(try decoder.decode(data), .final(eventID: "evt-1", speakerID: "speaker_2", language: "日语", text: "こんにちは"))
}

func testPartialEventsNeverBecomeFinalHistoryRecords() throws {
    var decoder = RealtimeEventDecoder()
    let data = Data(#"{"type":"transcript.delta","event_id":"evt-1","speaker_id":"speaker_1","text":"Hel"}"#.utf8)
    XCTAssertEqual(try decoder.decode(data), .delta(eventID: "evt-1", speakerID: "speaker_1", text: "Hel"))
}
```

- [ ] **Step 2: Run the focused test and observe the expected missing-type failure**

Run: `swift test --package-path apps/ios --filter RealtimeEventDecoderTests`
Expected: FAIL because `RealtimeEventDecoder` and the event types are not defined.

- [ ] **Step 3: Implement the bounded Core decoder**

Implement only `transcript.delta` and `transcript.final`; ignore unknown event types, reject missing IDs/text, cap each event at 64 KiB, and make decoder errors `Equatable` for tests.

- [ ] **Step 4: Run focused tests**

Run: `swift test --package-path apps/ios --filter RealtimeEventDecoderTests`
Expected: PASS, including malformed JSON, missing speaker, oversized text, duplicate final event fixtures.

- [ ] **Step 5: Run all Core tests**

Run: `swift test --package-path apps/ios`
Expected: PASS with the existing configuration, stream, and participant tests.

- [ ] **Step 6: Commit**

```sh
git add apps/ios/Core/TranslationModels.swift apps/ios/Core/RealtimeEvents.swift apps/ios/Tests/TwoPersonRoutingTests.swift apps/ios/Tests/RealtimeEventDecoderTests.swift
git commit -m "feat: add realtime speaker event contracts"
```

### Task 2: Realtime Provider Configuration and Secure Credential Access

**Files:**
- Modify: `apps/ios/Core/TranslationConfiguration.swift`
- Modify: `apps/ios/App/TranslationKeychain.swift`
- Modify: `apps/ios/App/TranslationStore.swift`
- Modify: `apps/ios/App/LibraryViews.swift`
- Modify: `apps/ios/App/Info.plist`
- Test: `apps/ios/Tests/TranslationConfigurationTests.swift`

**Interfaces:**
- `MultiSpeakerPreferences.realtimeBaseURL`, `realtimeModel`, `realtimeKeyAccount`, and `participants`.
- `TranslationKeychain.read(account:)`, `save(_:account:)`, and `remove(account:)`, preserving the current default translation account.
- `TranslationStore.twoPersonPreferences` persists participant settings and realtime endpoint fields.

- [ ] **Step 1: Write failing configuration tests**

```swift
func testRealtimeURLAcceptsSecureWebSocketEndpointAndRejectsRemotePlainHTTP() {
    XCTAssertTrue(MultiSpeakerPreferences(realtimeBaseURL: "wss://voice.example.com/stream").isValid)
    XCTAssertFalse(MultiSpeakerPreferences(realtimeBaseURL: "http://example.com/stream").isValid)
}

func testRealtimeKeyUsesSeparateKeychainAccountName() {
    XCTAssertEqual(TranslationKeychain.Account.realtime.rawValue, "realtime-api-key")
}
```

- [ ] **Step 2: Run focused tests and observe the expected failure**

Run: `swift test --package-path apps/ios --filter RealtimeConfiguration`
Expected: FAIL because realtime configuration/account APIs are not present.

- [ ] **Step 3: Implement persistence and validation**

Validate `wss://` remote endpoints and local/private `ws://` endpoints only. Keep realtime secrets separate from the translation Keychain account. Add Chinese Settings sections for realtime URL, model, and optional realtime key.

- [ ] **Step 4: Run tests and inspect Keychain/account behavior**

Run: `swift test --package-path apps/ios --filter RealtimeConfiguration`
Expected: PASS; no secret values appear in test output.

- [ ] **Step 5: Commit**

```sh
git add apps/ios/Core/TranslationConfiguration.swift apps/ios/App/TranslationKeychain.swift apps/ios/App/TranslationStore.swift apps/ios/App/LibraryViews.swift apps/ios/App/Info.plist apps/ios/Tests/TranslationConfigurationTests.swift
git commit -m "feat: configure realtime speaker service"
```

### Task 3: WebSocket Audio Transport

**Files:**
- Create: `apps/ios/App/RealtimeAudioTransport.swift`
- Modify: `apps/ios/App/SpeechRecognizer.swift` for shared audio session lifecycle helpers
- Create: `apps/ios/App/RealtimeAudioTransportTests.swift` only for injected WebSocket event sink and lifecycle state, with no live network
- Modify: `scripts/generate_project.py`
- Modify: `apps/ios/Mural.xcodeproj/project.pbxproj` through the generator to add the `MuralTests` unit-test bundle

**Interfaces:**
- `RealtimeAudioTransport.State`: `idle`, `connecting`, `connected`, `paused`, `stopped`, `failed(String)`.
- `RealtimeAudioTransport.start(configuration:participants:apiKey:) async throws`.
- `RealtimeAudioTransport.pause()`, `resume()`, `stop()`.
- `var onEvent: (@MainActor (RealtimeEvent) -> Void)?`, `var onState: (@MainActor (State) -> Void)?`.

- [ ] **Step 1: Write lifecycle tests against an injected fake WebSocket**

```swift
func testStopCancelsConnectionAndPreventsLateEvents() async {
    let socket = FakeWebSocket()
    let transport = RealtimeAudioTransport(socketFactory: { socket })
    await transport.start(configuration: fixture, participants: fixture.participants, apiKey: "test")
    transport.stop()
    socket.emit(finalEvent)
    XCTAssertTrue(transport.state == .stopped)
    XCTAssertEqual(transport.deliveredEventCount, 0)
}
```

- [ ] **Step 2: Add the native App unit-test target and run the focused test to observe missing transport failure**

Run: `python3 scripts/generate_project.py && xcodebuild -project apps/ios/Mural.xcodeproj -scheme Mural -destination 'generic/platform=iOS Simulator' test -only-testing:MuralTests/RealtimeAudioTransportTests`
Expected: FAIL because the transport and fake socket boundary are not defined.

- [ ] **Step 3: Implement WebSocket and PCM audio lifecycle**

Use `URLSessionWebSocketTask`, `AVAudioEngine` input tap, bounded PCM frames, explicit generation tokens, and cancellation checks. Send `session.configure` before audio. Do not log audio, API keys, or transcript content.

- [ ] **Step 4: Run focused tests and simulator build**

Run: `xcodebuild -project apps/ios/Mural.xcodeproj -scheme Mural -destination 'generic/platform=iOS Simulator' test -only-testing:MuralTests/RealtimeAudioTransportTests`
Expected: PASS; simulator uses the fake socket and no microphone.

- [ ] **Step 5: Commit**

```sh
git add apps/ios/App/RealtimeAudioTransport.swift apps/ios/App/SpeechRecognizer.swift apps/ios/App/RealtimeAudioTransportTests.swift scripts/generate_project.py apps/ios/Mural.xcodeproj
git commit -m "feat: stream realtime speaker audio"
```

### Task 4: Speaker Session Coordinator and Translation Fan-Out

**Files:**
- Create: `apps/ios/App/MultiSpeakerSession.swift`
- Modify: `apps/ios/App/TranslationAPIClient.swift` to accept per-request source/target language configuration and session generation cancellation
- Modify: `apps/ios/App/TranslationStore.swift`
- Create: `apps/ios/App/SpeechQueue.swift`
- Create: `apps/ios/App/MultiSpeakerSessionTests.swift`
- Modify: `scripts/generate_project.py` only if the `MuralTests` target needs an additional source file registration

**Interfaces:**
- `MultiSpeakerSession.start()`, `pause()`, `stop()`.
- `MultiSpeakerSession.onTurn: (@MainActor (TranslationTurn) -> Void)?`.
- `MultiSpeakerSession.onPartial: (@MainActor (String, String) -> Void)?`.
- `SpeechQueue.enqueue(text:voiceIdentifier:rate:)`, `stop()`, and `isSpeaking`.

- [ ] **Step 1: Write failing coordinator tests**

```swift
func testFinalEventFansOutToEveryOtherParticipantAndSavesOnlyFinalTurns() async {
    let session = makeSession()
    session.receive(.final(eventID: "evt-1", speakerID: "speaker_1", language: "英语", text: "Hello"))
    await session.waitForWork()
    XCTAssertEqual(session.turns.map(\.targetLanguage), ["中文"])
    XCTAssertEqual(store.twoPersonTurns.count, 1)
}

func testLateResponseFromOldGenerationIsDiscarded() async {
    let session = makeSession()
    session.receive(.final(eventID: "evt-1", speakerID: "speaker_1", language: "英语", text: "old"))
    session.stop()
    await session.waitForWork()
    XCTAssertTrue(session.turns.isEmpty)
}
```

- [ ] **Step 2: Run focused tests and observe missing coordinator failure**

Run: `xcodebuild -project apps/ios/Mural.xcodeproj -scheme Mural -destination 'generic/platform=iOS Simulator' test -only-testing:MuralTests/MultiSpeakerSessionTests`
Expected: FAIL because coordinator and queue are not defined.

- [ ] **Step 3: Implement deduplication, fan-out, cancellation, persistence, and serialized speech**

Reject unknown speakers, ignore duplicate final IDs, keep partials in memory only, create one request per receiver, discard stale responses by generation/event ID, save finalized turns, and enqueue speech in configured receiver order.

- [ ] **Step 4: Run tests and inspect mutation cases**

Run: `xcodebuild -project apps/ios/Mural.xcodeproj -scheme Mural -destination 'generic/platform=iOS Simulator' test -only-testing:MuralTests/MultiSpeakerSessionTests`
Expected: PASS for duplicates, unknown speaker, late response, queue order, cancellation, and provider error.

- [ ] **Step 5: Commit**

```sh
git add apps/ios/App/MultiSpeakerSession.swift apps/ios/App/TranslationAPIClient.swift apps/ios/App/TranslationStore.swift apps/ios/App/SpeechQueue.swift apps/ios/App/MultiSpeakerSessionTests.swift
git commit -m "feat: coordinate multi-speaker translation turns"
```

### Task 5: Chinese Multi-Speaker UI and Settings

**Files:**
- Modify: `apps/ios/App/RootView.swift`
- Create: `apps/ios/App/MultiSpeakerView.swift`
- Modify: `apps/ios/App/LibraryViews.swift`
- Modify: `apps/ios/App/TranslationViewModel.swift`
- Modify: `apps/ios/App/Design.swift` only for reusable speaker/turn styling
- Create: `apps/ios/App/MultiSpeakerViewTests.swift` for view-model state, not pixel snapshots
- Modify: `scripts/generate_project.py` only if the `MuralTests` target needs an additional source file registration

**Interfaces:**
- `MultiSpeakerView(model: TranslationViewModel)`.
- `TranslationViewModel.multiSpeakerState`, `startMultiSpeaker()`, `pauseMultiSpeaker()`, and `stopMultiSpeaker()`.
- Participant settings bind to `TranslationStore.twoPersonPreferences` and the expanded participant collection.

- [ ] **Step 1: Write failing state tests**

```swift
func testMultiSpeakerModeShowsConnectionAndPartialCaption() {
    let model = makeModel()
    model.receiveMultiSpeakerPartial(speakerID: "speaker_2", text: "你好")
    XCTAssertEqual(model.multiSpeakerState.partialCaption, "你好")
}
```

- [ ] **Step 2: Run focused test and observe missing UI state failure**

Run: `xcodebuild -project apps/ios/Mural.xcodeproj -scheme Mural -destination 'generic/platform=iOS Simulator' test -only-testing:MuralTests/MultiSpeakerViewTests`
Expected: FAIL because the state and view are not defined.

- [ ] **Step 3: Implement the Chinese UI**

Add the mode to the picker only after its state is connected, show participant count/rows, language/voice/rate controls, connection state, partial caption, finalized turns, pause/end buttons, and Chinese errors. Keep single-speaker mode behavior unchanged.

- [ ] **Step 4: Run simulator UI/state tests**

Run: `xcodebuild -project apps/ios/Mural.xcodeproj -scheme Mural -destination 'generic/platform=iOS Simulator' test -only-testing:MuralTests/MultiSpeakerViewTests`
Expected: PASS without microphone or network.

- [ ] **Step 5: Commit**

```sh
git add apps/ios/App/RootView.swift apps/ios/App/MultiSpeakerView.swift apps/ios/App/LibraryViews.swift apps/ios/App/TranslationViewModel.swift apps/ios/App/Design.swift apps/ios/App/MultiSpeakerViewTests.swift apps/ios/Mural.xcodeproj
git commit -m "feat: add Chinese multi-speaker translation UI"
```

### Task 6: Documentation, CI, and End-to-End Verification

**Files:**
- Modify: `README.md`
- Modify: `docs/build-and-test.md`
- Modify: `docs/run-on-iphone.md`
- Modify: `.github/workflows/checks.yml`
- Modify: `apps/ios/App/Info.plist` only if WebSocket/local-network permission keys require it

- [ ] **Step 1: Add protocol and setup documentation**

Document the required realtime JSON event contract, participant setup, separate realtime URL/key, provider echo cancellation requirement, limitations of unknown speakers, and no-background-recording rule.

- [ ] **Step 2: Run all Core tests**

Run: `swift test --package-path apps/ios`
Expected: PASS.

- [ ] **Step 3: Generate and build the iOS project**

Run:

```sh
python3 scripts/generate_project.py
xcodebuild -project apps/ios/Mural.xcodeproj -scheme Mural \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/DerivedData \
  CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES build
```

Expected: PASS with no generated-project drift.

- [ ] **Step 4: Run the App unit-test bundle in the simulator**

Run `xcodebuild -project apps/ios/Mural.xcodeproj -scheme Mural -destination 'generic/platform=iOS Simulator' test`. Expected: `MuralTests` passes with the fake transport and fake speech queue, without API credentials.

- [ ] **Step 5: Perform the real iPhone checks**

Use synthetic provider events for two and three participants. Verify permission flow, live partial caption, final event deduplication, translation fan-out, queue order, Bluetooth output, interruption, connection loss, and relaunch recovery. Do not record credentials, raw audio, or private conversation content.

- [ ] **Step 6: Commit documentation and final audit**

```sh
git add README.md docs/build-and-test.md docs/run-on-iphone.md .github/workflows/checks.yml apps/ios/App/Info.plist
git commit -m "docs: verify multi-speaker realtime translation"
```

## Self-Review Coverage

- Spec coverage: Tasks 1–2 cover contracts/configuration; Task 3 covers audio transport and creates the native App unit-test target; Task 4 covers translation and speech; Task 5 covers UI/persistence; Task 6 covers docs and device verification.
- Placeholder scan: no `TODO`, `TBD`, or unspecified provider response is required; provider adapter behavior is defined by the JSON event contract.
- Type consistency: `RealtimeEventDecoder`, `RealtimeAudioTransport`, `MultiSpeakerSession`, and `SpeechQueue` signatures are referenced consistently by later tasks; all App-layer tests run through the named `MuralTests` bundle.
- Review focus tests: malformed/oversized/partial/final events in Task 1; invalid URLs and separate credentials in Task 2; transport cancellation in Task 3; stale responses and queue order in Task 4; UI state in Task 5; device-only behavior in Task 6.
