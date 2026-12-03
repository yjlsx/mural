@preconcurrency import AVFoundation
import Foundation
import MuralCore

struct TurnPlaybackIssue: Equatable, Sendable {
    enum Reason: Equatable, Sendable { case checkOutput, interrupted, missingVoice, unavailable }
    let turnID: UUID
    let reason: Reason
    let message: String
}

struct TurnOutputRoute: Equatable {
    private struct Output: Hashable {
        let id: String
        let type: AVAudioSession.Port

        var sharedDestination: String? {
            switch type {
            case .builtInSpeaker: "iPhone 扬声器"
            case .airPlay: "AirPlay"
            case .carAudio: "车载音响"
            case .HDMI: "HDMI"
            case .displayPort: "DisplayPort"
            case .lineOut: "线路输出"
            default: nil
            }
        }
    }
    private let outputs: Set<Output>
    var isIdentified: Bool { !outputs.isEmpty && outputs.allSatisfy { !$0.id.isEmpty } }

    init(_ ports: [(id: String, type: AVAudioSession.Port)]) {
        outputs = Set(ports.map { Output(id: $0.id, type: $0.type) })
    }

    func newSharedDestinations(after previous: Self) -> [String] {
        Set(outputs.subtracting(previous.outputs).compactMap(\.sharedDestination)).sorted()
    }
}

enum TurnSpeechEnd { case finished, cancelled }

enum TurnSpeechError: LocalizedError {
    case missingVoice(String), unavailableOutput

    var errorDescription: String? {
        switch self {
        case .missingVoice(let language): "没有可用的\(language)朗读声音。请在 iPhone「设置 → 辅助功能」中下载该语言的声音，再点喇叭。"
        case .unavailableOutput: "无法使用音频输出。请检查耳机或扬声器后再试。"
        }
    }
}

@MainActor
protocol TurnSpeechOutput: AnyObject {
    var onEnd: ((AVSpeechUtterance, TurnSpeechEnd) -> Void)? { get set }
    var outputRoute: TurnOutputRoute { get }
    func preparePlayback(for turn: TranslationRecord, preferences: SpeechPreferences) throws -> AVSpeechUtterance
    func speak(_ utterance: AVSpeechUtterance)
    func stop()
    func releaseAudio()
    func discardPlaybackAfterMediaReset()
}

@MainActor
final class SystemTurnSpeechOutput: NSObject, TurnSpeechOutput, AVSpeechSynthesizerDelegate {
    var onEnd: ((AVSpeechUtterance, TurnSpeechEnd) -> Void)?
    var outputRoute: TurnOutputRoute {
        TurnOutputRoute(AVAudioSession.sharedInstance().currentRoute.outputs.map { ($0.uid, $0.portType) })
    }
    private var synthesizer: AVSpeechSynthesizer?
    private var ownsAudioSession = false

    func preparePlayback(for turn: TranslationRecord, preferences: SpeechPreferences) throws -> AVSpeechUtterance {
        let utterance = try Self.makeUtterance(for: turn, preferences: preferences)
        if synthesizer == nil {
            let player = AVSpeechSynthesizer()
            player.usesApplicationAudioSession = true
            player.delegate = self
            synthesizer = player
        }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
            ownsAudioSession = true
        } catch { throw TurnSpeechError.unavailableOutput }
        return utterance
    }

    static func makeUtterance(for turn: TranslationRecord, preferences: SpeechPreferences) throws -> AVSpeechUtterance {
        guard let voice = SpeechVoiceCatalog.voice(for: turn.targetLanguage, preferences: preferences) else {
            throw TurnSpeechError.missingVoice(turn.targetLanguage)
        }
        let utterance = AVSpeechUtterance(string: turn.translatedText)
        utterance.voice = voice
        utterance.rate = Float(preferences.rate.value)
        utterance.pitchMultiplier = Float(preferences.pitch.multiplier)
        return utterance
    }

    func speak(_ utterance: AVSpeechUtterance) { synthesizer?.speak(utterance) }
    func stop() { synthesizer?.stopSpeaking(at: .immediate) }
    func releaseAudio() {
        guard ownsAudioSession else { return }
        ownsAudioSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func discardPlaybackAfterMediaReset() {
        ownsAudioSession = false
        synthesizer?.delegate = nil
        synthesizer = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.onEnd?(utterance, .finished) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.onEnd?(utterance, .cancelled) }
    }
}

@MainActor
final class ProviderAudioPlayer: NSObject, AVAudioPlayerDelegate {
    var onEnd: ((UUID, TurnSpeechEnd) -> Void)?
    private var player: AVAudioPlayer?
    private var activeToken: UUID?
    private var ownsAudioSession = false

    func play(data: Data, token: UUID) throws {
        stop()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
            ownsAudioSession = true
        } catch {
            throw TurnSpeechError.unavailableOutput
        }
        let audioPlayer: AVAudioPlayer
        do {
            audioPlayer = try AVAudioPlayer(data: data)
        } catch {
            releaseAudio()
            throw TurnSpeechError.unavailableOutput
        }
        audioPlayer.delegate = self
        audioPlayer.prepareToPlay()
        guard audioPlayer.play() else {
            releaseAudio()
            throw TurnSpeechError.unavailableOutput
        }
        player = audioPlayer
        activeToken = token
    }

    func stop() {
        player?.delegate = nil
        player?.stop()
        player = nil
        activeToken = nil
    }

    func releaseAudio() {
        guard ownsAudioSession else { return }
        ownsAudioSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func discardAfterMediaReset() {
        ownsAudioSession = false
        player?.delegate = nil
        player = nil
        activeToken = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == finishedID, let token = self.activeToken else { return }
            self.player = nil
            self.activeToken = nil
            self.onEnd?(token, .finished)
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let failedID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == failedID, let token = self.activeToken else { return }
            self.player = nil
            self.activeToken = nil
            self.onEnd?(token, .cancelled)
        }
    }
}
