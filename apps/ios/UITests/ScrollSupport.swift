import XCTest

@MainActor
extension XCUIApplication {
    func reveal(_ element: XCUIElement, swipes: Int = 8, file: StaticString = #filePath, line: UInt = #line) {
        scroll(toward: element, swipes: swipes) { element.exists && element.isHittable }
        XCTAssertTrue(element.exists && element.isHittable, "滚动后仍无法点按：\(element)", file: file, line: line)
    }

    func locate(_ element: XCUIElement, timeout: TimeInterval = 5, swipes: Int = 8, file: StaticString = #filePath, line: UInt = #line) {
        if element.waitForExistence(timeout: timeout) { return }
        scroll(toward: element, swipes: swipes) { element.exists }
        XCTAssertTrue(element.exists, "滚动后仍未出现：\(element)", file: file, line: line)
    }

    private func scroll(toward element: XCUIElement, swipes: Int, until reached: () -> Bool) {
        let startsAbove = element.exists && element.frame.midY < frame.midY
        for _ in 0..<swipes where !reached() {
            if startsAbove { swipeDown(velocity: .slow) } else { swipeUp(velocity: .slow) }
        }
        for _ in 0..<(swipes * 2) where !reached() {
            if startsAbove { swipeUp(velocity: .slow) } else { swipeDown(velocity: .slow) }
        }
    }
}
