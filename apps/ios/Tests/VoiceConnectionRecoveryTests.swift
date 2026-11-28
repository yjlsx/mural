import XCTest
@testable import MuralCore

@MainActor final class VoiceConnectionRecoveryTests: XCTestCase {
    func testBriefHandoffRecoversAndLaterDisconnectFailsOnce() async throws {
        var failures = 0
        let timeout = expectation(description: "A sustained disconnect reports call loss")
        timeout.assertForOverFulfill = false
        let recovery = VoiceConnectionRecovery(timeout: .milliseconds(100)) {
            failures += 1
            timeout.fulfill()
        }
        recovery.disconnected()
        recovery.connected()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(failures, 0)
        recovery.disconnected()
        await fulfillment(of: [timeout], timeout: 2)
        XCTAssertEqual(failures, 1)
        recovery.disconnected()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(failures, 1)
    }

    func testRepeatedDisconnectDoesNotExtendDeadline() async throws {
        var failures = 0
        let timeout = expectation(description: "Repeated disconnects still report call loss")
        let recovery = VoiceConnectionRecovery(timeout: .milliseconds(100)) {
            failures += 1
            timeout.fulfill()
        }
        recovery.disconnected()
        try await Task.sleep(for: .milliseconds(30))
        recovery.disconnected()
        await fulfillment(of: [timeout], timeout: 2)
        XCTAssertEqual(failures, 1)
    }

    func testClosingAndStartingAnotherCallCancelsOldTimer() async throws {
        var failures = 0
        let recovery = VoiceConnectionRecovery(timeout: .milliseconds(100)) { failures += 1 }
        recovery.disconnected()
        recovery.connected() // close / disconnect
        recovery.disconnected() // next call
        recovery.connected()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(failures, 0)
    }
}
