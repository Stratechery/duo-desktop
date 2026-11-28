import GlassActSession
import SwiftUI
import UIKit
import XCTest
@testable import DuoDesktop

/// The Mac "…" page's Input (⌃Space) and Emoji (⌃⌘Space) keys in esc's and tab's places (a way to change the
/// Mac's keyboard type if it gets stuck on the wrong one); the PC "…" page and the
/// normal page unchanged.
final class InputEmojiKeysTests: XCTestCase {
    private func ids(_ rows: [[MacKeyboardLayout.Cell]]) -> [[String]] { rows.map { $0.map(\.id) } }

    func testShortcutsAreControlSpaceAndControlCommandSpace() {
        XCTAssertEqual(MacShortcut.inputSource.code, 49)
        XCTAssertEqual(MacShortcut.inputSource.modifiers, .control)
        XCTAssertEqual(MacShortcut.emojiPicker.code, 49)
        XCTAssertEqual(MacShortcut.emojiPicker.modifiers, [.control, .command])
        XCTAssertEqual(MacShortcut.inputSource.face, "Input")
        XCTAssertEqual(MacShortcut.emojiPicker.face, "Emoji")
    }

    /// 16:9 band (open screen, either trackpad side: the keys never flip) and the closed-screen page, which builds
    /// its cells with `SpecialKeysLayout.cell`.
    func testMacMorePageHasInputAndEmojiInEscAndTabPlaces() {
        let more = SpecialKeysLayout.rows(functionKeys: true)
        XCTAssertEqual(more[2][0].id, "s-input")
        XCTAssertEqual(more[2][1].id, "s-emoji")
        XCTAssertEqual(SpecialKeysLayout.cell("escape", functionKeys: true).id, "s-input")
        XCTAssertEqual(SpecialKeysLayout.cell("tab", functionKeys: true).id, "s-emoji")
        // 16:10 "…" page: Input and Emoji where esc and tab were.
        let ten = ids(SixteenTenKeysLayout.rows(functionKeys: true))
        XCTAssertEqual(Array(ten[1].suffix(2)), ["s-input", "s-emoji"])
        XCTAssertFalse(ten.joined().contains("k-escape"))
    }

    func testNormalPageAndPCMorePageUnchanged() {
        let normal = SpecialKeysLayout.rows(functionKeys: false)
        XCTAssertEqual(Array(normal[2].prefix(2).map(\.id)), ["k-escape", "k-tab"])
        XCTAssertEqual(SpecialKeysLayout.cell("escape", functionKeys: false).id, "k-escape")
        let pc = SpecialKeysLayout.rows(functionKeys: true, windows: true)
        XCTAssertEqual(Array(pc[2].prefix(2).map(\.id)), ["k-printscreen", "s-taskview"])
        XCTAssertEqual(Array(ids(SixteenTenKeysLayout.rows(functionKeys: false))[1].prefix(2)), ["k-escape", "k-tab"])
        // The PC's 16:10 "…" page keeps esc and tab, as before.
        XCTAssertEqual(Array(ids(SixteenTenKeysLayout.rows(functionKeys: true, windows: true))[1].suffix(2)),
                       ["k-escape", "k-tab"])
    }

    /// One press sends the modifiers down in order, Space down and up, the modifiers up.
    func testPressesSendTheChords() {
        let ctrl = KeyMap.Modifier.control, cmd = KeyMap.Modifier.command
        func sent(_ s: MacShortcut) -> [(UInt16, UInt8, UInt32)] {
            let r = Recorder()
            MacKeyboardEngine(sink: r).sendShortcut(s)
            return r.events.map { (UInt16($0.x), $0.kind, UInt32(bitPattern: Int32($0.a))) }
        }
        let input = sent(.inputSource)
        XCTAssertEqual(input.map(\.0), [ctrl.keyCode!, 49, 49, ctrl.keyCode!])
        XCTAssertEqual(input.map(\.2), [ctrl.eventFlags, ctrl.eventFlags, ctrl.eventFlags, 0])
        let emoji = sent(.emojiPicker)
        let both = ctrl.eventFlags | cmd.eventFlags
        XCTAssertEqual(emoji.map(\.0), [ctrl.keyCode!, cmd.keyCode!, 49, 49, cmd.keyCode!, ctrl.keyCode!])
        XCTAssertEqual(emoji.map(\.2), [ctrl.eventFlags, both, both, both, ctrl.eventFlags, 0])
    }

    func testInfoBubbleExplainsBothKeys() {
        let after = KeyInfo.uprightSections()[1].entries.map(\.id)
        XCTAssertTrue(after.contains("s-input") && after.contains("s-emoji"))
        XCTAssertTrue(KeyInfo.description(.shortcut(.inputSource)).contains("Control-Space"))
        XCTAssertTrue(KeyInfo.description(.shortcut(.emojiPicker)).contains("Control-Command-Space"))
    }
}

/// Pictures of the Mac "…" page (16:9 and 16:10) and, for comparison, the PC's, drawn in the simulator.
/// `TEST_RUNNER_DUO_SNAPSHOT_DIR=… xcodebuild test -only-testing:DuoDesktopTests/InputEmojiKeysSnapshot`.
@MainActor
final class InputEmojiKeysSnapshot: XCTestCase {
    func testRenderMorePages() throws {
        guard let dir = ProcessInfo.processInfo.environment["DUO_SNAPSHOT_DIR"] else {
            throw XCTSkip("set TEST_RUNNER_DUO_SNAPSHOT_DIR to render")
        }
        let width: CGFloat = 400
        for (name, shape, target) in [("mac-16x9", PictureShape.sixteenNine, KeyTarget.mac),
                                      ("mac-16x10", .sixteenTen, .mac), ("pc-16x9", .sixteenNine, .windows)] {
            let engine = MacKeyboardEngine(sink: Recorder())
            engine.target = target
            let state = KeyboardState(engine: engine)
            state.functionKeys = true
            let rows = shape == .sixteenTen ? SixteenTenKeysLayout.rowCount : SpecialKeysLayout.rowCount
            let metrics = SpecialKeysView.metrics(width: width, keyHeight: 40)
            let size = CGSize(width: width + 16, height: metrics.height(rows: rows) + 16)
            let view = SpecialKeysView(state: state, pad: TrackpadEngine(sink: Recorder()), metrics: metrics,
                                       shape: shape)
                .padding(8).frame(width: size.width, height: size.height).background(Color.black)
            let host = UIHostingController(rootView: view)
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
            window.overrideUserInterfaceStyle = .dark
            window.rootViewController = host
            window.makeKeyAndVisible()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                host.view.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
            }
            try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: dir + "/input-emoji-more-\(name).png"))
            window.isHidden = true
        }
    }
}
