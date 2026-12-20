import XCTest
@testable import Flowy

final class Row9PreviewCleanupTests: XCTestCase {
    @MainActor
    func testLeavingPracticeDiscardsModelPreviewWithoutInterruptingOrdinaryWork() async {
        for ordinaryStatus in [AppStatus.recording, .transcribing] {
            for action in [nil, .setUpLater, .back, .advance] as [SetupPresentation.Action?] {
                let rig = Row9SetupRig()
                defer { rig.tearDown() }
                rig.send(.advance)
                rig.send(.startPractice)
                rig.send(.stopPractice)
                rig.finish(transcript: "Private preview")
                rig.beginOrdinaryWork(at: ordinaryStatus)

                if let action {
                    rig.send(action)
                } else {
                    rig.setup.discard() // The window close callback's cleanup.
                }

                let context = "\(String(describing: action)) while \(ordinaryStatus)"
                XCTAssertNil(rig.practiceTranscript, context)
                XCTAssertEqual(rig.status, ordinaryStatus, context)
            }
        }
    }
}
