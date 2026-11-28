import AVFoundation
import UIKit
import XCTest
@testable import Mural

final class RealtimeAudioCaptureTests: XCTestCase {
    func testPCMConversionUsesMono16BitLittleEndian() throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320))
        input.frameLength = 320
        for index in 0..<320 { input.floatChannelData![0][index] = 0.5 }
        let converter = try RealtimePCMConverter(inputFormat: format)
        let data = try converter.convert(input)
        XCTAssertEqual(data.count, 640)
        let bytes = [UInt8](data)
        for offset in stride(from: 0, to: bytes.count, by: 2) {
            let sample = Int16(bitPattern: UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8)
            XCTAssertLessThanOrEqual(abs(Int(sample) - 16_384), 1)
        }
    }

    func testNetworkCongestionStopsAtTwoSecondsIncludingSendingFrame() {
        let buffer = RealtimePCMBuffer()
        XCTAssertTrue(buffer.append(Data(repeating: 0, count: 64_000)))
        XCTAssertEqual(buffer.take()?.count, 64_000)
        XCTAssertFalse(buffer.append(Data([0, 0])))
        buffer.sent(byteCount: 64_000)
        XCTAssertTrue(buffer.append(Data([0, 0])))
        buffer.cancel()
        XCTAssertNil(buffer.take())
    }

    func testOverflowNotificationIsCoalescedAndStopIsNotAnOverflow() {
        let buffer = RealtimePCMBuffer()
        XCTAssertTrue(buffer.append(Data(repeating: 0, count: 64_000)))
        for _ in 0..<100 { XCTAssertFalse(buffer.append(Data([0, 0]))) }
        XCTAssertTrue(buffer.claimFailureNotification())
        XCTAssertFalse(buffer.claimFailureNotification())
        buffer.cancel()
        let stopped = RealtimePCMBuffer()
        stopped.finish()
        XCTAssertFalse(stopped.append(Data([0, 0])))
        XCTAssertFalse(stopped.claimFailureNotification())
        stopped.cancel()
    }

    @MainActor
    func testOnlyDisruptiveAudioNotificationsInterruptCapture() {
        let notifications: [(Notification, Bool)] = [
            (Notification(name: UIApplication.didEnterBackgroundNotification), true),
            (Notification(name: AVAudioSession.interruptionNotification, userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]), true),
            (Notification(name: AVAudioSession.interruptionNotification, userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue]), false),
            (Notification(name: AVAudioSession.routeChangeNotification, userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]), true),
            (Notification(name: AVAudioSession.routeChangeNotification, userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.categoryChange.rawValue]), false)
        ]
        for (notification, expected) in notifications {
            XCTAssertEqual(RealtimeAudioCapture.shouldInterrupt(notification), expected)
        }
    }
}
