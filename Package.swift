// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "labellink",
    platforms: [.macOS(.v14)],
    targets: [
        // Everything that needs no printer: protocol bytes, label layout, templates.
        .target(name: "LabelCore"),
        // The Mac app. It is the only process that touches Bluetooth.
        .executableTarget(name: "LabelLinkApp", dependencies: ["LabelCore"]),
        // Command line tool and MCP server. They talk to the app over a local socket.
        .executableTarget(name: "labellink-cli", dependencies: ["LabelCore"], path: "Sources/labellink"),
        .testTarget(name: "LabelCoreTests", dependencies: ["LabelCore"]),
        .testTarget(name: "LabelLinkAppTests", dependencies: ["LabelLinkApp", "LabelCore"]),
    ]
)
