@preconcurrency import AVFoundation
import Foundation
import MuralCore
import os
@preconcurrency import Speech

enum SpeechPermissionIssue: Equatable {
    case microphoneDenied, recognitionDenied, bothDenied, restricted, unknown

    var offersSettings: Bool { self == .microphoneDenied || self == .recognitionDenied || self == .bothDenied }

    var message: String {
        switch self {
        case .microphoneDenied: "麦克风权限未开启。可在 iPhone 设置中允许麦克风，或改用打字。"
        case .recognitionDenied: "语音识别权限未开启。可在 iPhone 设置中允许语音识别，或改用打字。"
        case .bothDenied: "麦克风和语音识别权限都未开启。可在 iPhone 设置中允许这两项权限，或改用打字。"
        case .restricted: "此设备限制使用语音识别，可以继续打字翻译。"
        case .unknown: "暂时无法确认语音权限，可以继续打字翻译。"
        }
    }
}

enum SpeechPermissionStep: Equatable {
    case granted, askRecognition, askMicrophone, blocked(SpeechPermissionIssue)

    init(_ speech: SFSpeechRecognizerAuthorizationStatus, _ microphone: AVAudioApplication.recordPermission) {
        if speech == .restricted { self = .blocked(.restricted) }
        else if speech == .denied && microphone == .denied { self = .blocked(.bothDenied) }
        else if speech == .denied { self = .blocked(.recognitionDenied) }
        else if microphone == .denied { self = .blocked(.microphoneDenied) }
        else if speech == .notDetermined && (microphone == .undetermined || microphone == .granted) { self = .askRecognition }
        else if speech == .authorized && microphone == .undetermined { self = .askMicrophone }
        else if speech == .authorized && microphone == .granted { self = .granted }
        else { self = .blocked(.unknown) }
    }

    var needsPrompt: Bool { self == .askRecognition || self == .askMicrophone }
}

enum OfflineSpeechReadiness: Equatable {
    case local(needsPermission: Bool), blocked(SpeechPermissionIssue), unavailable, noLocalRecognition

    init(authorization: SFSpeechRecognizerAuthorizationStatus, microphone: AVAudioApplication.recordPermission,
         available: Bool, supportsLocal: Bool) {
        let step = SpeechPermissionStep(authorization, microphone)
        if case .blocked(let issue) = step { self = .blocked(issue); return }
        if !available { self = .unavailable }
        else if !supportsLocal { self = .noLocalRecognition }
        else { self = .local(needsPermission: step.needsPrompt) }
    }

    var message: String {
        switch self {
        case .local(true): "系统报告支持本机语音识别。首次点「说话」时仍需授权，尚未试录。"
        case .local(false): "系统报告支持本机语音识别，权限已开启。未试录，出发前建议在飞行模式下说一句确认。"
        case .blocked(let issue): issue.message
        case .unavailable: "系统暂未提供这一语言的语音识别。可稍后重新检查，或改用打字。"
        case .noLocalRecognition: "系统目前不支持这一语言的本机语音识别。请改用打字；安装翻译包不等于能离线收音。"
        }
    }
}

enum SpeechCaptureEvent: Equatable, Sendable {
    case audioReady, partial(String), final(String), interrupted(lastTranscript: String?)

    init?(transcript: String?, isFinal: Bool, failed: Bool) {
        if failed { self = .interrupted(lastTranscript: transcript) }
        else if let transcript { self = isFinal ? .final(transcript) : .partial(transcript) }
        else { return nil }
    }
}

extension SpokenTranscript {
    /// Rewrites recognizer text so partial, final and interrupted events carry the whole turn,
    /// even when the recognizer restarted its transcript after a pause.
    mutating func assemble(_ event: SpeechCaptureEvent) -> SpeechCaptureEvent {
        switch event {
        case .audioReady: event
        case .partial(let text): .partial(update(text))
        case .final(let text): .final(update(text))
        case .interrupted(let text): .interrupted(lastTranscript: text.map { update($0) })
        }
    }
}

@MainActor
private final class SpokenTranscriptRelay {
    private var transcript = SpokenTranscript()
    func assemble(_ event: SpeechCaptureEvent) -> SpeechCaptureEvent { transcript.assemble(event) }
}

struct SpeechFinalizationWindow {
    private let quietPeriod: Duration
    private let limit: ContinuousClock.Instant
    private var lastTranscript: String
    private(set) var deadline: ContinuousClock.Instant

    init(start: ContinuousClock.Instant, quietPeriod: Duration, lastTranscript: String?) {
        self.quietPeriod = quietPeriod
        self.lastTranscript = lastTranscript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        limit = start.advanced(by: .seconds(6))
        deadline = min(start.advanced(by: quietPeriod), limit)
    }

    mutating func notePartial(_ transcript: String, at now: ContinuousClock.Instant) -> Bool {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != lastTranscript, now < deadline else { return false }
        lastTranscript = trimmed
        let next = min(now.advanced(by: quietPeriod), limit)
        guard next > deadline else { return false }
        deadline = next
        return true
    }
}

struct CaptureInputRoute {
    let portIDs: Set<String>
    let sourceLabel: String?

    init(_ inputs: [(id: String, type: AVAudioSession.Port)]) {
        portIDs = Set(inputs.map(\.id).filter { !$0.isEmpty })
        guard inputs.count == 1, let input = inputs.first, !input.id.isEmpty else { sourceLabel = nil; return }
        switch input.type {
        case .builtInMic: sourceLabel = "iPhone 麦克风"
        case .bluetoothHFP: sourceLabel = "蓝牙麦克风"
        case .headsetMic: sourceLabel = "有线耳机麦克风"
        case .usbAudio: sourceLabel = "USB 音频输入"
        default: sourceLabel = nil
        }
    }
}

@MainActor
protocol SpeechCapturing: AnyObject {
    var permissionStep: SpeechPermissionStep { get }
    var inputRoute: CaptureInputRoute { get }
    var onAudioLevel: (@MainActor @Sendable (Double) -> Void)? { get set }
    func requestAccess() async -> SpeechPermissionIssue?
    func start(locale: Locale, onDeviceOnly: Bool, receive: @escaping @MainActor @Sendable (SpeechCaptureEvent) -> Void) throws -> Set<String>
    func endInput()
    func cancel()
    func discardCaptureAfterMediaReset()
}

extension SpeechCapturing {
    var onAudioLevel: (@MainActor @Sendable (Double) -> Void)? {
        get { nil }
        set {}
    }
}

@MainActor
final class SpeechRecognizer: SpeechCapturing {
    var onAudioLevel: (@MainActor @Sendable (Double) -> Void)?
    private var audioEngine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var cachedRecognizers: [String: SFSpeechRecognizer] = [:]
    private var tapInstalled = false
    private var ownsAudioSession = false

    var inputRoute: CaptureInputRoute {
        CaptureInputRoute(AVAudioSession.sharedInstance().currentRoute.inputs.map { ($0.uid, $0.portType) })
    }

    var permissionStep: SpeechPermissionStep {
        SpeechPermissionStep(SFSpeechRecognizer.authorizationStatus(), AVAudioApplication.shared.recordPermission)
    }

    func requestAccess() async -> SpeechPermissionIssue? {
        guard !Task.isCancelled else { return .unknown }
        var step = permissionStep
        if step == .askRecognition {
            let status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            step = SpeechPermissionStep(status, AVAudioApplication.shared.recordPermission)
        }
        guard !Task.isCancelled else { return .unknown }
        switch step {
        case .granted: return nil
        case .blocked(let issue): return issue
        case .askRecognition: return .unknown
        case .askMicrophone: return await AVAudioApplication.requestRecordPermission() ? nil : .microphoneDenied
        }
    }

    private static func matchingRecognizer(for locale: Locale) -> SFSpeechRecognizer? {
        guard let language = locale.language.languageCode, let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.locale.language.languageCode == language else { return nil }
        return recognizer
    }

    static func offlineReadiness(for locale: Locale) -> OfflineSpeechReadiness {
        let recognizer = matchingRecognizer(for: locale)
        return OfflineSpeechReadiness(authorization: SFSpeechRecognizer.authorizationStatus(), microphone: AVAudioApplication.shared.recordPermission,
                                      available: recognizer?.isAvailable == true, supportsLocal: recognizer?.supportsOnDeviceRecognition == true)
    }

    private func cachedRecognizer(for locale: Locale) -> SFSpeechRecognizer? {
        if let existing = cachedRecognizers[locale.identifier] { return existing }
        guard let created = Self.matchingRecognizer(for: locale) else { return nil }
        cachedRecognizers[locale.identifier] = created
        return created
    }

    func start(locale: Locale, onDeviceOnly: Bool, receive: @escaping @MainActor @Sendable (SpeechCaptureEvent) -> Void) throws -> Set<String> {
        guard let recognizer = cachedRecognizer(for: locale), recognizer.isAvailable else {
            throw CaptureError(message: "当前语言的语音识别暂不可用。请点「原文语言」更换收音语言，或用键盘输入。")
        }
        guard !onDeviceOnly || recognizer.supportsOnDeviceRecognition else {
            throw CaptureError(message: "这台设备暂不支持该语言的本机语音识别。请改用文字输入，或选择其他原文语言。")
        }
        let session = AVAudioSession.sharedInstance()
        do {
            #if compiler(>=6.2)
            let bluetoothOption: AVAudioSession.CategoryOptions = .allowBluetoothHFP
            #else
            let bluetoothOption: AVAudioSession.CategoryOptions = .allowBluetooth
            #endif
            try session.setCategory(.record, mode: .measurement, options: [bluetoothOption])
            try session.setActive(true)
            ownsAudioSession = true
            let initialInputs = inputRoute.portIDs
            let engine = AVAudioEngine()
            audioEngine = engine
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw CaptureError(message: "未找到可用麦克风。请检查输入设备或改用文字输入。")
            }
            let audioRequest = SFSpeechAudioBufferRecognitionRequest()
            audioRequest.shouldReportPartialResults = true
            audioRequest.requiresOnDeviceRecognition = onDeviceOnly
            audioRequest.addsPunctuation = true
            audioRequest.taskHint = .dictation
            request = audioRequest
            let levelHandler = onAudioLevel
            input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.audioTap(for: audioRequest, onLevel: levelHandler, receive: receive))
            tapInstalled = true
            engine.prepare()
            try engine.start()
            let relay = SpokenTranscriptRelay()
            task = recognizer.recognitionTask(with: audioRequest, resultHandler: Self.resultHandler { event in receive(relay.assemble(event)) })
            return initialInputs
        } catch {
            cancel()
            throw error
        }
    }

    func endInput() {
        // Signal end-of-audio first so SFSpeechRecognizer starts finalizing immediately
        // instead of waiting behind AVAudioEngine and AVAudioSession teardown.
        request?.endAudio()
        request = nil
        if let audioEngine, audioEngine.isRunning { audioEngine.stop() }
        if tapInstalled { audioEngine?.inputNode.removeTap(onBus: 0); tapInstalled = false }
        audioEngine?.reset()
        audioEngine = nil
        if ownsAudioSession {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(.soloAmbient, mode: .default, options: [])
            ownsAudioSession = false
        }
    }

    func cancel() {
        endInput()
        task?.cancel()
        task = nil
    }

    func discardCaptureAfterMediaReset() {
        ownsAudioSession = false
        tapInstalled = false
        audioEngine = nil
        request = nil
        task?.cancel()
        task = nil
        cachedRecognizers.removeAll()
    }

    nonisolated static func audioTap(
        for request: SFSpeechAudioBufferRecognitionRequest,
        receive: @escaping @MainActor @Sendable (SpeechCaptureEvent) -> Void
    ) -> AVAudioNodeTapBlock {
        audioTap(for: request, onLevel: nil, receive: receive)
    }

    nonisolated static func audioTap(
        for request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: (@MainActor @Sendable (Double) -> Void)?,
        receive: @escaping @MainActor @Sendable (SpeechCaptureEvent) -> Void
    ) -> AVAudioNodeTapBlock {
        struct TapState: Sendable {
            var signalled = false
            var lastLevelTime: UInt64 = 0
        }
        let state = OSAllocatedUnfairLock(initialState: TapState())
        let levelIntervalNS: UInt64 = 65_000_000
        return { buffer, _ in
            guard buffer.frameLength > 0 else { return }
            request.append(buffer)
            let now = DispatchTime.now().uptimeNanoseconds
            let action: (sendReady: Bool, sendLevel: Bool)? = state.withLockIfAvailable { current in
                let sendReady = !current.signalled
                if sendReady { current.signalled = true }
                let sendLevel = onLevel != nil && (current.lastLevelTime == 0 || now &- current.lastLevelTime >= levelIntervalNS)
                if sendLevel { current.lastLevelTime = now }
                return (sendReady, sendLevel)
            }
            if action?.sendReady == true { DispatchQueue.main.async { receive(.audioReady) } }
            if action?.sendLevel == true, let onLevel {
                let level = Self.normalizedLevel(from: buffer)
                DispatchQueue.main.async { onLevel(level) }
            }
        }
    }

    private nonisolated static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> Double {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0, let channelData = buffer.floatChannelData else { return 0 }
        let samples = channelData[0]
        var sum: Float = 0
        for index in 0..<frameCount {
            let sample = samples[index]
            sum += sample * sample
        }
        let rms = sqrtf(sum / Float(frameCount))
        guard rms.isFinite, rms > 0 else { return 0 }
        let decibels = 20 * log10f(rms)
        let normalized = (decibels + 50) / 42
        return Double(min(1, max(0, normalized)))
    }

    private nonisolated static func resultHandler(_ receive: @escaping @MainActor @Sendable (SpeechCaptureEvent) -> Void) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            guard let event = SpeechCaptureEvent(transcript: result?.bestTranscription.formattedString,
                                                 isFinal: result?.isFinal == true, failed: error != nil) else { return }
            DispatchQueue.main.async { receive(event) }
        }
    }

    private struct CaptureError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
