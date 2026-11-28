# Multi-Speaker Realtime Translation Design

> Status: historical draft, not an implemented or provider-verified design. The generic protocol below does not match Soniox's real token protocol. Its replacement is `docs/superpowers/specs/2026-10-02-soniox-multi-speaker-design.md`, awaiting human review. See `docs/realtime-provider-research.md` for current provider evidence and corrections. Do not implement this historical contract as if an existing service supports it.

## Goal

Extend the Chinese iOS Mural translation app with a continuous conversation mode for two to six people. The app must accept a speaker-aware realtime audio service, translate each finalized utterance into the configured participants' languages, show the source and translated text, and play translations through a serialized speech queue.

## Proposed Scope

- The existing single-speaker live translation, text translation, configurable translation Base URL, model, API Key, system voice selection and local history remain available.
- The new mode is a separate **多人对话** mode; it does not silently replace the existing single-speaker mode.
- Speaker identification is supplied by an external realtime audio/speaker-diarization service. Local iOS Speech recognition remains the fallback for single-speaker mode only.
- The first version supports two to six configured participants. A participant has an ID, display name, source language, output voice and speech rate.
- No account service, shared API key, backend deployment or third-party source dependency is added to the iOS repository.

## User Flow

1. The user opens **多人对话** and selects two to six participants.
2. Each participant is assigned a source language and an output voice. A participant's source language may not be `自动识别` in the first version because the speaker-aware service must return a stable language or the client must know the configured language.
3. The user enters a separate realtime audio Base URL and optional realtime model in Settings. The existing translation Base URL and model remain the translation provider configuration.
4. The user taps **开始多人对话**. The app requests microphone access, opens the realtime audio transport, and displays connection state.
5. The realtime service emits partial and final speaker events. Partial text is shown as a live caption but is never sent to the translation API or saved.
6. On a final event, the app resolves the speaker, translates the source text into each configured receiver language, presents the results as one turn, and enqueues speech output in receiver order.
7. While the phone is speaking, the app temporarily suppresses or marks its own output so the output is not fed back as a new user event. The microphone remains logically active but provider-side echo cancellation is required.
8. The user can pause or end the session. Ending cancels pending translation requests, closes the realtime transport, stops the speech queue, and saves only finalized turns.

## Protocol Contract

The realtime endpoint is configurable and uses a WebSocket URL derived from the configured Base URL. The client sends a JSON session message after connection:

```json
{
  "type": "session.configure",
  "model": "realtime-model",
  "participants": [
    { "id": "speaker_1", "language": "英语" },
    { "id": "speaker_2", "language": "中文" }
  ],
  "audio": { "format": "pcm_s16le", "sample_rate": 16000 },
  "diarization": { "enabled": true, "max_speakers": 2 }
}
```

The service emits events of this shape:

```json
{
  "type": "transcript.delta",
  "event_id": "evt_123",
  "speaker_id": "speaker_1",
  "text": "Hello"
}
```

```json
{
  "type": "transcript.final",
  "event_id": "evt_123",
  "speaker_id": "speaker_1",
  "language": "英语",
  "text": "Hello, how are you?"
}
```

Required client behavior:

- Unknown event types are ignored and logged only as content-free diagnostics.
- Unknown `speaker_id` final events are shown as **未知说话人** and are not translated until the user maps that speaker or the service sends a valid configured ID.
- Partial events replace the current partial caption for the same event ID; they never create history records.
- Final events are deduplicated by `event_id` and limited to a bounded text size.
- Invalid JSON, missing speaker ID, missing text or oversized events produce a recoverable error and do not crash the app.
- Provider errors stop the affected turn and leave the session available for retry when the transport remains connected.

## Translation and Speech

The translation client remains the OpenAI-compatible Chat Completions client already used by the app. For a finalized source turn from speaker A, the app creates one translation request per other configured participant, using:

```text
source language = speaker A language
target language = receiver language
```

Requests share the configured provider, are cancellable, and are keyed by the final event ID. A late response is discarded when the session generation or event ID no longer matches.

The speech queue accepts `(turnID, receiverID, text, voiceID, rate)` items. It is FIFO, cancellable, and never starts a second utterance while one is speaking. The queue uses `AVSpeechSynthesizer` with the receiver's selected voice. A queue item is removed after `didFinish` or `didCancel`; an unavailable voice falls back to the receiver's language default voice.

## UI and Persistence

The main mode picker gains **多人对话**. Its screen contains:

- participant count control from 2 through 6;
- participant rows with name, language, voice and rate;
- connection status and microphone state;
- current speaker captions and translated result rows;
- pause/end controls;
- a compact notice when a speaker is unknown or a translation fails.

Settings contains a separate **多人实时接口** section for the realtime Base URL and model. The translation Base URL and model remain in the existing section. API Keys remain in Keychain; if the realtime service needs a separate credential, it uses a separate Keychain account and is never exported.

Finalized multi-speaker turns are stored locally with the session ID, event ID, speaker ID, source language, target language, source text, translated text, and timestamp. Partial captions are not persisted. Existing single-speaker `TranslationRecord` history remains backward-compatible.

## Failure Handling

- Microphone permission denied: show a Chinese permission message and do not open the transport.
- Invalid realtime URL: reject it before connecting; remote HTTP is rejected and local/private HTTP is allowed for development.
- Connection loss: stop audio capture, mark the session interrupted, retain finalized turns, and show **连接已断开，已保存已完成的翻译**.
- Translation 401/403/404/429: show the existing localized provider advice and keep the source turn visible.
- Speech output failure: show the translated text and continue the queue with the next item.
- App backgrounding: pause capture and speech; never continue recording in the background without explicit platform support.

## Testing

- Core tests cover participant validation, receiver routing, event deduplication, partial-to-final assembly, unknown speakers, oversized events, malformed JSON, and cancellation generation checks.
- App tests cover realtime configuration persistence, separate Keychain accounts, participant settings persistence, and speech queue FIFO behavior with a fake synthesizer boundary.
- A macOS simulator build checks compilation and the non-microphone UI flow.
- A real iPhone check covers permission prompts, 2-person and 3-person synthetic provider events, output queue behavior, Bluetooth audio, interruption, connection loss, and relaunch recovery.

## Non-Goals

- The client will not implement its own neural speaker-diarization model in the first version.
- The client will not infer a person's identity from voice alone without a provider `speaker_id` or explicit user mapping.
- The client will not create or deploy the realtime provider service.
