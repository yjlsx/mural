import XCTest
import SwiftUI
import MuralCore
@testable import Mural

@MainActor
final class LearningLifecycleTests: XCTestCase {
    func testPermissionDialogDoesNotEndLearningButBackgroundDoes() {
        XCTAssertFalse(LearningConversationView.shouldStopLearning(for: .inactive))
        XCTAssertFalse(LearningConversationView.shouldStopLearning(for: .active))
        XCTAssertTrue(LearningConversationView.shouldStopLearning(for: .background))
    }

    func testLeavingConsentScreenDoesNotResumeLearning() throws {
        let store = try LearningStore(inMemory: true)
        store.updatePreferences { $0.aiConsentVersion = 0 }
        var credentialReads = 0
        let coordinator = ConversationCoordinator(store: store, configuration: .init(), credentialReader: {
            credentialReads += 1
            return nil
        })
        coordinator.start()
        XCTAssertTrue(coordinator.showAIConsent)
        coordinator.stopImmediately()
        coordinator.acceptAIConsent()
        coordinator.resumeAfterAIConsent()
        XCTAssertFalse(coordinator.showAIConsent)
        XCTAssertFalse(coordinator.isRunning)
        XCTAssertNil(coordinator.session)
        XCTAssertEqual(credentialReads, 0)
        coordinator.stopImmediately()
        XCTAssertFalse(coordinator.translating)
    }
}
