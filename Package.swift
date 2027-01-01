// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MeetDocs",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "MeetDocsCore", path: "macOS/Core"),
        .executableTarget(name: "MeetDocs", dependencies: ["MeetDocsCore"], path: "macOS/App",
                          exclude: ["Info.plist"],
                          linkerSettings: [
                              .unsafeFlags(["-Xlinker", "-interposable"], .when(configuration: .debug))
                          ]),
        .testTarget(name: "MeetDocsCoreTests", dependencies: ["MeetDocsCore"], path: "macOS/Tests"),
    ]
)
