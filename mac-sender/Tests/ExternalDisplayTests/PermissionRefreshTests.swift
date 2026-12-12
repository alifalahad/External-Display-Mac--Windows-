// =============================================================================
// PermissionRefreshTests.swift — After an update, macOS's permissions again
// =============================================================================
// Which of its own permission entries the app resets at launch: only after its
// code changed (another version or build) and only those not in effect.
// =============================================================================

import XCTest
@testable import ExternalDisplay

final class PermissionRefreshTests: XCTestCase {

    func testOnlyANewVersionWithoutThePermissionIsReset() {
        let reset = PermissionRefresh.servicesToReset
        XCTAssertEqual(reset("aa", "aa", false, false), [], "the same code as at the last start: nothing")
        XCTAssertEqual(reset("aa", "bb", true, true), [], "a new version that keeps both (one certificate): nothing")
        XCTAssertEqual(reset("aa", "bb", false, true), ["Accessibility"])
        XCTAssertEqual(reset("aa", "bb", true, false), ["ScreenCapture"])
        XCTAssertEqual(reset("aa", "bb", false, false), ["Accessibility", "ScreenCapture"])
        XCTAssertEqual(reset(nil, "bb", false, true), ["Accessibility"], "1.1.0 and older never noted their code")
        XCTAssertEqual(reset(nil, "", false, false), [], "its code unknown: nothing")
    }

    func testTheCodeHashIsThisCodesSignature() {
        // The test runner is signed (ad hoc at least): a SHA-1 or SHA-256 cdhash, the same twice
        guard let hash = PermissionRefresh.codeHash() else { return XCTFail("no code hash") }
        XCTAssertTrue(hash.count == 40 || hash.count == 64, hash)
        XCTAssertTrue(hash.allSatisfy(\.isHexDigit))
        XCTAssertEqual(PermissionRefresh.codeHash(), hash)
    }
}
