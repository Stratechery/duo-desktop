// swift-tools-version:5.9
// JetKVM native client engine for Duo Desktop. MIT, written from scratch (no JetKVM code copied).
import PackageDescription

let package = Package(
    name: "JetKVMClient",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "JetKVMProtocol", targets: ["JetKVMProtocol"]),
        .library(name: "JetKVMClient", targets: ["JetKVMClient"]),
        .library(name: "TinyPilotProtocol", targets: ["TinyPilotProtocol"]),
        .executable(name: "jetkvm-probe", targets: ["jetkvm-probe"]),
        .executable(name: "tinypilot-standin", targets: ["tinypilot-standin"]),
        .executable(name: "tinypilot-drive", targets: ["tinypilot-drive"]),
    ],
    dependencies: [
        // Pinned exactly. BSD-3-Clause (build scripts) + WebRTC's BSD-style licence. See LICENSES.md.
        .package(url: "https://github.com/stasel/WebRTC.git", exact: "158.0.0"),
    ],
    targets: [
        // Pure Swift: wire formats only (hidrpc, signaling, JSON-RPC events, login). No WebRTC. Unit tested.
        .target(name: "JetKVMProtocol"),
        // The session: login, signaling WebSocket, WebRTC peer connection, video, input, take-over.
        .target(name: "JetKVMClient", dependencies: [
            "JetKVMProtocol",
            .product(name: "WebRTC", package: "WebRTC"),
        ]),
        // Command-line live check: connect, save one frame as PNG, nudge the pointer, press shift, disconnect.
        .executableTarget(name: "jetkvm-probe", dependencies: ["JetKVMClient"]),
        // TinyPilot's control channel and picture (facts from its MIT source), sharing JetKVM's HID types.
        .target(name: "TinyPilotProtocol", dependencies: ["JetKVMProtocol"]),
        // Test tools, never shipped: a local stand-in for the device, and a driver that sends through the session.
        .executableTarget(name: "tinypilot-standin"),
        .executableTarget(name: "tinypilot-drive", dependencies: ["TinyPilotProtocol", "JetKVMProtocol"]),
        .testTarget(name: "JetKVMProtocolTests", dependencies: ["JetKVMProtocol"]),
        .testTarget(name: "TinyPilotProtocolTests", dependencies: ["TinyPilotProtocol"]),
        // Review fixes (review finding 4): the connect deadline, with the network steps replaced (no JetKVM).
        .testTarget(name: "JetKVMClientTests", dependencies: [
            "JetKVMClient", .product(name: "WebRTC", package: "WebRTC"),
        ]),
    ]
)
