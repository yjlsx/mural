@preconcurrency import AVFoundation
import Foundation
import MuralCore

enum ConversationAudioMode { case sharedCapture, standalonePlayback }

@MainActor
protocol ConversationSpeechPlaying: AnyObject {
    var onCompletion: ((ConversationSegmentID, Bool) -> Void)? { get set }
    func play(_ item: ConversationSpeechItem, audioMode: ConversationAudioMode) throws
    func stop()
}

@MainActor
protocol ConversationSpeechSynthesizing: AnyObject {
    var onFinish: ((AVSpeechUtterance, Bool) -> Void)? { get set }
    func speak(_ utterance: AVSpeechUtterance)
    func stop()
}

@MainActor
final class ConversationSpeechPlayer: ConversationSpeechPlaying {
    var onCompletion: ((ConversationSegmentID, Bool) -> Void)?
    private let synthesizer: any ConversationSpeechSynthesizing
    private let activateStandalone: () throws -> Void
    private let releaseStandalone: () -> Void
    private var utterance: AVSpeechUtterance?
    private var item: ConversationSpeechItem?
    private var ownsSession = false

    init(synthesizer: (any ConversationSpeechSynthesizing)? = nil, activateStandalone: (() throws -> Void)? = nil, releaseStandalone: (() -> Void)? = nil) {
        self.synthesizer = synthesizer ?? SystemConversationSynthesizer()
        self.activateStandalone = activateStandalone ?? {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try audio.setActive(true)
        }
        self.releaseStandalone = releaseStandalone ?? {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        self.synthesizer.onFinish = { [weak self] utterance, success in self?.finished(utterance, success: success) }
    }

    func play(_ item: ConversationSpeechItem, audioMode: ConversationAudioMode) throws {
        guard self.item == nil else { throw RealtimeSpeechError(message: "已有译文正在朗读。") }
        guard !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if audioMode == .standalonePlayback {
            try activateStandalone()
            ownsSession = true
        }
        let utterance = AVSpeechUtterance(string: item.text)
        utterance.voice = SpeechVoiceCatalog.voice(identifier: item.voiceIdentifier, language: item.targetLanguage.title)
        utterance.rate = Float(item.rate.value)
        self.utterance = utterance
        self.item = item
        synthesizer.speak(utterance)
    }

    func stop() {
        let cancelled = item
        utterance = nil; item = nil
        synthesizer.stop()
        releaseOwnedSession()
        if let cancelled { onCompletion?(cancelled.segmentID, false) }
    }

    private func finished(_ utterance: AVSpeechUtterance, success: Bool) {
        guard self.utterance === utterance, let item else { return }
        self.utterance = nil; self.item = nil
        releaseOwnedSession()
        onCompletion?(item.segmentID, success)
    }

    private func releaseOwnedSession() {
        guard ownsSession else { return }
        ownsSession = false
        releaseStandalone()
    }
}

@MainActor
private final class SystemConversationSynthesizer: NSObject, ConversationSpeechSynthesizing, AVSpeechSynthesizerDelegate {
    var onFinish: ((AVSpeechUtterance, Bool) -> Void)?
    private let synthesizer = AVSpeechSynthesizer()
    override init() { super.init(); synthesizer.delegate = self }
    func speak(_ utterance: AVSpeechUtterance) { synthesizer.speak(utterance) }
    func stop() { synthesizer.stopSpeaking(at: .immediate) }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.onFinish?(utterance, true) }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.onFinish?(utterance, false) }
    }
}
