import XCTest

/// KVM step 2 fit fix, remaining proofs: on a web console's page, a pinch zooms in, a drag pans, and Fit goes back to
/// the whole width. Read-only: the gestures land on the page's picture area only; nothing is typed, nobody signs in.
/// A run script seeds a made-up computer and gives DUO_CZ_ARGS (which computer, Trust press, layout).
@MainActor
final class ConsoleZoomUITests: XCTestCase {
    private let app = XCUIApplication()
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
        guard env["DUO_CZ_UI"] != nil else { throw XCTSkip("DUO_CZ_UI not set") }
        XCUIDevice.shared.orientation = .portrait
    }

    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let a = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        a.name = name; a.lifetime = .keepAlways; add(a)
        if let dir = env["DUO_CZ_SHOTS"] {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(env["DUO_CZ_LABEL"] ?? "run")-\(name).png"))
        }
    }

    private func pause(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    func testPinchZoomsDragPansFitReturns() {
        // Words split at spaces; "%" stands for a space inside one (a computer's name).
        app.launchArguments = ["--no-app-lock"] + (env["DUO_CZ_ARGS"].map {
            $0.split(separator: " ").map { $0.replacingOccurrences(of: "%", with: " ") }
        } ?? [])
        app.launch()
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 30), "the console page")
        pause(12)
        shot("1-fitted")
        page.pinch(withScale: 2, velocity: 1)
        pause(2)
        shot("2-zoomed")
        // One drag up and to the left, starting on the page's empty middle (never on a key of the page's keyboard):
        // moves the view towards the page's lower right part.
        let from = page.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.55))
        from.press(forDuration: 0.05, thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.15)))
        pause(2)
        shot("3-zoomed-panned")
        let fit = app.buttons["webConsoleFit"]
        XCTAssertTrue(fit.exists, "Fit button")
        fit.tap()
        pause(2)
        shot("4-fit-again")
    }
}
