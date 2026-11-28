@preconcurrency import AVFoundation
import Foundation
import UIKit

struct RealtimeSpeechError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
protocol RealtimeAudioCapturing: AnyObject {
    func requestPermission() async -> Bool
    func start(onPCM: @escaping @Sendable (Data) -> Void, onInterruption: @escaping @Sendable (String) -> Void) throws
    func stop()
}

final class RealtimePCMConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let outputFormat: AVAudioFormat

    init(inputFormat: AVAudioFormat) throws {
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: inputFormat, to: output) else {
            throw RealtimeSpeechError(message: "当前音频输入格式无法转换。")
        }
        self.converter = converter
        outputFormat = output
    }

    // The capture tap calls this converter serially; it retains resampling state between buffers.
    func convert(_ input: AVAudioPCMBuffer) throws -> Data {
        var result = Data()
        var supplied = false
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * 16_000 / input.format.sampleRate)) + 64
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
                throw RealtimeSpeechError(message: "无法分配音频转换缓冲。")
            }
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                guard !supplied else { state.pointee = .noDataNow; return nil }
                supplied = true
                state.pointee = .haveData
                return input
            }
            guard status != .error, error == nil else { throw RealtimeSpeechError(message: "音频格式转换失败。") }
            if output.frameLength > 0, let samples = output.int16ChannelData?[0] {
                result.append(Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.size))
            }
            if status == .inputRanDry || status == .endOfStream { return result }
            guard output.frameLength > 0 else { throw RealtimeSpeechError(message: "音频转换未产生数据。") }
        }
    }
}

final class RealtimePCMBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [Data] = []
    private var outstandingBytes = 0
    private var finished = false
    private var cancelled = false
    private var failurePending = false
    private var failureNotificationClaimed = false
    let signals: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() {
        let stream = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        signals = stream.stream
        continuation = stream.continuation
    }

    func append(_ data: Data) -> Bool {
        lock.lock()
        guard !cancelled, !finished else { lock.unlock(); return false }
        guard data.count % 2 == 0, data.count <= 64_000 - outstandingBytes else {
            failurePending = true
            lock.unlock()
            return false
        }
        if !data.isEmpty { frames.append(data); outstandingBytes += data.count }
        lock.unlock()
        continuation.yield(())
        return true
    }

    func claimFailureNotification(forInterruption: Bool = false) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, !finished else { return false }
        if forInterruption { failurePending = true }
        guard failurePending, !failureNotificationClaimed else { return false }
        failureNotificationClaimed = true
        return true
    }

    func take() -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, !frames.isEmpty else { return nil }
        return frames.removeFirst()
    }

    func sent(byteCount: Int) {
        lock.lock(); outstandingBytes = max(0, outstandingBytes - byteCount); lock.unlock()
    }

    var inputHasDrained: Bool {
        lock.lock(); defer { lock.unlock() }
        return finished && !cancelled && outstandingBytes == 0
    }

    func finish() {
        lock.lock(); finished = true; lock.unlock()
        continuation.yield(())
    }

    func cancel() {
        lock.lock(); cancelled = true; frames = []; outstandingBytes = 0; lock.unlock()
        continuation.finish()
    }
}

@MainActor
final class RealtimeAudioCapture: RealtimeAudioCapturing {
    private let engine = AVAudioEngine()
    private var tapInstalled = false
    private var ownsSession = false
    private var notifications: [NSObjectProtocol] = []
    private var generation = UUID()

    func requestPermission() async -> Bool { await AVAudioApplication.requestRecordPermission() }

    func start(onPCM: @escaping @Sendable (Data) -> Void, onInterruption: @escaping @Sendable (String) -> Void) throws {
        stop()
        let id = generation
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            ownsSession = true
            let input = engine.inputNode
            try input.setVoiceProcessingEnabled(true)
            let format = input.outputFormat(forBus: 0)
            let converter = try RealtimePCMConverter(inputFormat: format)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                do { let data = try converter.convert(buffer); if !data.isEmpty { onPCM(data) } }
                catch { onInterruption("音频转换中断，请重新开始。") }
            }
            tapInstalled = true
            let center = NotificationCenter.default
            for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification, UIApplication.didEnterBackgroundNotification] {
                notifications.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                    guard Self.shouldInterrupt(notification) else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == id else { return }
                        self.stop()
                        onInterruption("录音因后台、音频中断或设备断开而结束。")
                    }
                })
            }
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            throw RealtimeSpeechError(message: "无法开启连续录音，请检查麦克风权限和音频设备。")
        }
    }

    nonisolated static func shouldInterrupt(_ notification: Notification) -> Bool {
        let route = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        let interruption = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        return notification.name == UIApplication.didEnterBackgroundNotification ||
            (notification.name == AVAudioSession.interruptionNotification && interruption == AVAudioSession.InterruptionType.began.rawValue) ||
            (notification.name == AVAudioSession.routeChangeNotification && route == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue)
    }

    func stop() {
        generation = UUID()
        for observer in notifications { NotificationCenter.default.removeObserver(observer) }
        notifications = []
        engine.stop()
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        if ownsSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsSession = false
        }
    }
}
