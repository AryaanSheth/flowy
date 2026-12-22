import AppKit
import SwiftUI
import XCTest
@testable import Flowy

final class WorkspaceNavigationTests: XCTestCase {
    @MainActor
    func testGroupReselectionPreservesPageAndSwitchUsesFirstPage() {
        var selection = SettingsPage.dictionary
        let navigation = SettingsNavigation(selection: Binding(get: { selection }, set: { selection = $0 }))
        navigation.group.wrappedValue = .library
        XCTAssertEqual(selection, .dictionary)
        navigation.group.wrappedValue = .dictation
        XCTAssertEqual(selection, .dictation)
        navigation.group.wrappedValue = .library
        XCTAssertEqual(selection, .history)
        navigation.group.wrappedValue = .ai
        XCTAssertEqual(selection, .ai)
        navigation.group.wrappedValue = .settings
        XCTAssertEqual(selection, .system)
        navigation.group.wrappedValue = .settings
        XCTAssertEqual(selection, .system)
    }

    @MainActor
    func testChangingNavigationPresentationDoesNotWriteSelection() throws {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        guard !app.isActive, app.activationPolicy() == .prohibited else { return XCTFail("Active test host") }
        for page in SettingsPage.allCases {
            let selection = Binding(get: { page }, set: { XCTFail("Unexpected selection: \($0)") })
            let host = NSHostingView(rootView: SettingsNavigation(selection: selection))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 320),
                                  styleMask: [.titled], backing: .buffered, defer: true)
            window.contentView = host
            for rail in [false, true, false] {
                host.rootView = SettingsNavigation(selection: selection, rail: rail)
                window.setContentSize(.init(width: rail ? SettingsNavigation.railWidth : 440, height: 320))
                host.layoutSubtreeIfNeeded()
                XCTAssertLessThanOrEqual(host.fittingSize.width, host.bounds.width)
                XCTAssertFalse(window.isVisible || window.isKeyWindow || app.isActive)
            }
        }
    }
}
