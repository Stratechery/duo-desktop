import CoreGraphics
import SwiftUI
import UIKit
import XCTest
@testable import DuoDesktop

/// Dvorak: the "Our Keyboard" setting (QWERTY default) and the Dvorak letters page of our own keyboard. Every
/// expected face and character here is written by hand.
@MainActor
final class DvorakOwnKeyboardTests: XCTestCase {
    private typealias Layout = TouchKeyboardLayout

    private func suite() -> UserDefaults {
        let name = "dvorak-m5-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    /// Proof 1: nothing stored → QWERTY; Dvorak stored → a new model reads Dvorak; back to QWERTY works.
    func testSettingDefaultsToQwertyAndRoundTrips() {
        let d = suite()
        XCTAssertNil(d.object(forKey: "ownKeyboardArrangement"))
        XCTAssertEqual(TouchKeyboardModel(engine: MacKeyboardEngine(sink: Recorder()), defaults: d).arrangement, .qwerty)
        d.set("dvorak", forKey: "ownKeyboardArrangement") // what @AppStorage writes for the Dvorak choice
        XCTAssertEqual(TouchKeyboardModel(engine: MacKeyboardEngine(sink: Recorder()), defaults: d).arrangement, .dvorak)
        d.set("qwerty", forKey: "ownKeyboardArrangement")
        XCTAssertEqual(TouchKeyboardModel(engine: MacKeyboardEngine(sink: Recorder()), defaults: d).arrangement, .qwerty)
        d.set("colemak", forKey: "ownKeyboardArrangement") // an unknown value reads as the default
        XCTAssertEqual(Layout.Arrangement.stored(in: d), .qwerty)
        XCTAssertEqual(Layout.Arrangement.storageKey, "ownKeyboardArrangement")
        XCTAssertEqual(Layout.Arrangement.allCases.map(\.title), ["QWERTY", "Dvorak"])
    }

    /// The Dvorak rows by hand; all 26 letters once; the 123 and symbols pages the same for both choices; QWERTY's
    /// rows as before.
    func testRowsByHand() {
        func letters(_ row: [TouchKey]) -> String { String(row.compactMap { if case let .char(c) = $0 { c } else { nil } }) }
        let d = Layout.rows(.letters, .dvorak)
        XCTAssertEqual(d.map(letters), ["pyfgcrl", "aoeuidhtns", "qjkxbmwvz", ""])
        XCTAssertEqual(d[2].first, .shift); XCTAssertEqual(d[2].last, .delete)
        XCTAssertEqual(d[3], [.page(.numbers), .space, .ret])
        XCTAssertEqual(Set(d.map(letters).joined()), Set("abcdefghijklmnopqrstuvwxyz"))
        XCTAssertEqual(d.map(letters).joined().count, 26)
        XCTAssertEqual(Layout.rows(.letters, .qwerty).map(letters), ["qwertyuiop", "asdfghjkl", "zxcvbnm", ""])
        XCTAssertEqual(Layout.rows(.letters), Layout.rows(.letters, .qwerty))
        for p in [Layout.Page.numbers, .symbols] { XCTAssertEqual(Layout.rows(p, .dvorak), Layout.rows(p, .qwerty)) }
    }

    private static let sizes: [(String, Layout.Sizes, CGFloat)] = [("sideways", .sideways, 589),
                                                                   ("upright", .portrait, 402)]

    /// The area a finger can hit for a key (sideways the key itself; upright the key plus half gaps), as the view.
    private func area(_ f: CGRect, _ s: Layout.Sizes, _ w: CGFloat) -> CGRect {
        s.fixedHeights ? Layout.touchArea(f, width: w, sizes: s) : f
    }

    /// Proof 2a: at both sizes, the key under each letter frame's centre is that key; touched through
    /// `TouchKeyboardModel` it shows the hand-written face and sends a down/up whose `b` is that letter (and with
    /// Shift once, the capital). The same for QWERTY.
    func testLettersTypedMatchFaces() {
        let faces: [(Layout.Arrangement, String)] = [(.qwerty, "qwertyuiopasdfghjklzxcvbnm"),
                                                     (.dvorak, "pyfgcrlaoeuidhtnsqjkxbmwvz")]
        for (arr, expected) in faces {
            for (name, s, w) in Self.sizes {
                let frames = Layout.frames(.letters, width: w, sizes: s, arrangement: arr)
                let letterFrames = frames.filter { if case .char = $0.key { true } else { false } }
                    .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
                XCTAssertEqual(letterFrames.count, 26, "\(arr) \(name)")
                for (i, item) in letterFrames.enumerated() {
                    let want = Array(expected)[i]
                    let centre = CGPoint(x: item.frame.midX, y: item.frame.midY)
                    let hit = frames.filter { area($0.frame, s, w).contains(centre) }
                    XCTAssertEqual(hit.map(\.key), [item.key], "\(arr) \(name) \(want): one key under the centre")
                    guard let key = hit.first?.key else { continue }
                    let r = Recorder(), e = MacKeyboardEngine(sink: r)
                    e.sendsCharacters = true
                    let m = TouchKeyboardModel(engine: e, defaults: suite())
                    m.arrangement = arr
                    XCTAssertEqual(m.label(key), String(want).uppercased(), "\(arr) \(name) face")
                    m.touchDown(key); m.lifted(key)
                    let lower = Int(want.unicodeScalars.first!.value)
                    XCTAssertEqual(r.events.map(\.kind), [5, 6], "\(arr) \(name) \(want)")
                    XCTAssertEqual(r.events.map(\.b), [lower, lower], "\(arr) \(name) \(want)")
                    XCTAssertEqual(r.events.first?.x, Int(MacTyping.keys[want]!.code), "\(arr) \(name) \(want) code")
                    r.events.removeAll()
                    m.tapShift(at: 100); m.touchDown(key); m.lifted(key)
                    let upper = Int(Character(want.uppercased()).unicodeScalars.first!.value)
                    XCTAssertEqual(r.events.map(\.b), [upper, upper], "\(arr) \(name) \(want) with Shift")
                    XCTAssertEqual(m.shift, .off)
                }
            }
        }
    }

    /// Geometry: on Dvorak every key is inside the keyboard and none overlap, at both sizes; rows 1, 2 and the bottom
    /// row at the letter pitch as QWERTY's; row 3's nine letters share the room between ⇧ and ⌫ evenly (the 123
    /// page's rule), each exactly as wide as the 123 page's rule gives nine keys. QWERTY's frames are unchanged.
    /// Prints every key's width and touch area (the result's table).
    func testDvorakGeometryAndTouchAreas() {
        for (name, s, w) in Self.sizes {
            let h = Layout.height(width: w, sizes: s)
            let f = Layout.frames(.letters, width: w, sizes: s, arrangement: .dvorak)
            XCTAssertEqual(f.count, 26 + 2 + 3)
            for a in f {
                XCTAssertTrue(CGRect(x: 0, y: 0, width: w, height: h).insetBy(dx: -0.01, dy: -0.01).contains(a.frame),
                              "\(name) \(a.key.id)")
                for b in f where b.key.id != a.key.id {
                    XCTAssertFalse(a.frame.insetBy(dx: 0.5, dy: 0.5).intersects(b.frame), "\(name) \(a.key.id) vs \(b.key.id)")
                }
                let t = area(a.frame, s, w)
                print(String(format: "M5 %@ %@ key %.1f x %.1f at x %.1f y %.1f; touch %.1f x %.1f", name, a.key.id,
                             a.frame.width, a.frame.height, a.frame.minX, a.frame.minY, t.width, t.height))
            }
            let k = w / s.drawnWidth
            let room = (s.drawnWidth - 2 * s.side) - 2 * s.wideKey - 2 * s.gapX
            let even = (room - 8 * s.gapX) / 9 * k
            for c in "qjkxbmwvz" {
                let fr = f.first { $0.key == .char(c) }!.frame
                XCTAssertEqual(fr.width, even, accuracy: 0.01, "\(name) \(c)")
            }
            let q = Layout.frames(.letters, width: w, sizes: s)
            let qq = Layout.frames(.letters, width: w, sizes: s, arrangement: .qwerty)
            XCTAssertEqual(q.map(\.key), qq.map(\.key)); XCTAssertEqual(q.map(\.frame), qq.map(\.frame))
            // QWERTY's third row is still letters at the letter width.
            XCTAssertEqual(q.first { $0.key == .char("z") }!.frame.width, s.keyW * k, accuracy: 0.01)
            // The ⇧, ⌫ and bottom-row frames are the same on both.
            for key in [TouchKey.shift, .delete, .page(.numbers), .space, .ret] {
                XCTAssertEqual(f.first { $0.key == key }!.frame, q.first { $0.key == key }!.frame, "\(name) \(key.id)")
            }
        }
    }
}

/// Proof 3: pictures on Dvorak into `DUO_SNAPSHOT_DIR`/dvorak-m5/ (only when `TEST_RUNNER_DUO_SNAPSHOT_DIR` is set).
@MainActor
final class DvorakOwnKeyboardSnapshotTests: XCTestCase {
    func testRenderDvorak() throws {
        guard ProcessInfo.processInfo.environment["DUO_SNAPSHOT_DIR"] != nil else {
            throw XCTSkip("set TEST_RUNNER_DUO_SNAPSHOT_DIR to render")
        }
        for (scheme, look) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            let parts = SessionParts(sink: Recorder())
            let kb = TouchKeyboardModel(engine: parts.keyboard.engine)
            kb.arrangement = .dvorak
            try OwnKeyboardRender.write(try OwnKeyboardRender.sideways(kb, parts: parts, scheme: scheme),
                                        "dvorak-duo-open-sideways-\(look)")
            // A normal iPhone upright: our keyboard at the normal-iPhone width (402), portrait sizes.
            let up = TouchKeyboardModel(engine: MacKeyboardEngine(sink: Recorder()))
            up.arrangement = .dvorak
            let w: CGFloat = 402, h = TouchKeyboardLayout.height(width: w, sizes: .portrait)
            let view = TouchKeyboardView(model: up, width: w, sizes: .portrait)
                .frame(width: w, height: h).background(Color(uiColor: .systemGroupedBackground))
            try OwnKeyboardRender.write(try OwnKeyboardRender.image(view, size: CGSize(width: w, height: h), scheme: scheme),
                                        "dvorak-iphone-upright-keyboard-\(look)")
        }
    }

    /// Finish item 2: the real main menu (`MacListScreen`) with "Our Keyboard" stored as Dvorak, in a stand-in window
    /// tall enough (402 x 2400) that the whole list shows without scrolling, light and dark. The app's stored
    /// setting is put back afterwards.
    func testRenderSettingRow() throws {
        guard ProcessInfo.processInfo.environment["DUO_SNAPSHOT_DIR"] != nil else {
            throw XCTSkip("set TEST_RUNNER_DUO_SNAPSHOT_DIR to render")
        }
        let key = TouchKeyboardLayout.Arrangement.storageKey, d = UserDefaults.standard
        let before = d.object(forKey: key)
        defer { if let b = before { d.set(b, forKey: key) } else { d.removeObject(forKey: key) } }
        d.set(TouchKeyboardLayout.Arrangement.dvorak.rawValue, forKey: key)
        for (scheme, look) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            let view = MacListScreen(model: SessionModel.app, list: MacList(), lock: AppLock(bypass: true))
                .frame(width: 402, height: 2400)
            try OwnKeyboardRender.write(try OwnKeyboardRender.image(view, size: CGSize(width: 402, height: 2400),
                                                                    scheme: scheme),
                                        "dvorak-setting-row-menu-\(look)")
        }
    }
}
