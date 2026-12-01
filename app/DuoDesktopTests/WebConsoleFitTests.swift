import CoreGraphics
import WebKit
import XCTest
@testable import DuoDesktop

/// The web view is a computer's width, shrunk so its whole width is visible.
final class WebConsoleFitTests: XCTestCase {
    /// Open Duo, closed Duo, iPad portrait: shrunk so the computer-wide view is exactly the screen's width, and the
    /// shrunk view fills the screen area (nothing past the edge, nothing left empty).
    func testShrunkToTheScreenWidth() {
        for v in [CGSize(width: 669, height: 760), CGSize(width: 402, height: 724), CGSize(width: 820, height: 1100)] {
            let l = WebConsoleFit.layout(v)
            XCTAssertEqual(l.size.width, WebConsoleFit.desktopWidth, accuracy: 0.001, "\(v)")
            XCTAssertEqual(l.size.width * l.scale, v.width, accuracy: 0.001, "\(v)")
            XCTAssertEqual(l.size.height * l.scale, v.height, accuracy: 0.001, "\(v)")
        }
    }

    /// A screen wider than a computer's: the page at its own size, never enlarged.
    func testNeverEnlarged() {
        let l = WebConsoleFit.layout(CGSize(width: 1180, height: 760))
        XCTAssertEqual(l.scale, 1)
        XCTAssertEqual(l.size, CGSize(width: 1180, height: 760))
    }

    /// Before layout (no size): nothing is scaled.
    func testNoSize() {
        XCTAssertEqual(WebConsoleFit.layout(.zero).scale, 1)
    }

    /// The holder lays the web view out at that size and shrink, centred in the screen area.
    @MainActor func testHolderLaysOutTheWebView() {
        let h = WebConsoleHolder(WKWebView(frame: .zero, configuration: WebConsolePage.configuration()))
        h.frame = CGRect(x: 0, y: 0, width: 402, height: 724)
        h.layoutIfNeeded()
        XCTAssertEqual(h.web.bounds.width, WebConsoleFit.desktopWidth, accuracy: 0.001)
        XCTAssertEqual(h.web.frame.minX, 0, accuracy: 0.01)
        XCTAssertEqual(h.web.frame.width, 402, accuracy: 0.01)
        XCTAssertEqual(h.web.frame.height, 724, accuracy: 0.01)
    }
}
