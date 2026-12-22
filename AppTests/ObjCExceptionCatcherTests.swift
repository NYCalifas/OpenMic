import Foundation
import Testing
@testable import OpenMic

/// AVAudioEngine raises NSException (which Swift can't catch) from installTap when the mic
/// changes under it; this crashed build 202612171307. The catcher turns it into a value.
@Suite("ObjCExceptionCatcher (installTap crash fix)")
struct ObjCExceptionCatcherTests {
    @Test func returnsTheRaisedException() {
        let caught = OMCatchObjCException {
            NSException(name: .invalidArgumentException, reason: "format mismatch", userInfo: nil).raise()
        }
        #expect(caught?.name == .invalidArgumentException)
        #expect(caught?.reason == "format mismatch")
    }

    @Test func returnsNilAndRunsTheBlockWhenNothingIsRaised() {
        var ran = false
        let caught = OMCatchObjCException { ran = true }
        #expect(caught == nil)
        #expect(ran)
    }
}
