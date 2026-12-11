// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "agtermCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "agtermCore", targets: ["agtermCore"]),
        .library(name: "AgtermResponsibility", targets: ["AgtermResponsibility"]),
        .library(name: "ClaudeUsage", targets: ["ClaudeUsage"]),
        .library(name: "IconImage", targets: ["IconImage"]),
        .executable(name: "agtermctl", targets: ["agtermctl"]),
        .executable(name: "agterm-server", targets: ["agterm-server"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.3.0"),
        .package(url: "https://github.com/dduan/TOMLDecoder", from: "0.4.5"),
        .package(url: "https://github.com/fwcd/swift-qrcode-generator", from: "2.0.2"),
    ],
    targets: [
        .target(name: "agtermCore", dependencies: [.product(name: "TOMLDecoder", package: "TOMLDecoder")]),
        .target(name: "AgtermResponsibility"),
        // Claude Code's transcripts, cost and limits. It depends on nothing here, so agtermCore stays agent-agnostic.
        .target(name: "ClaudeUsage"),
        .target(name: "IconImage"),
        .testTarget(name: "ClaudeUsageTests", dependencies: ["ClaudeUsage"]),
        .testTarget(name: "agtermCoreTests", dependencies: ["agtermCore"]),
        .target(
            name: "agtermctlKit",
            dependencies: [
                "agtermCore",
                "IconImage",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "QRCodeGenerator", package: "swift-qrcode-generator"),
            ]
        ),
        .executableTarget(name: "agtermctl", dependencies: ["agtermctlKit"]),
        // debug-only fixture: it imports agtermctlKit @testable, and release builds name their products.
        .executableTarget(name: "session-wait-watchdog-probe", dependencies: ["agtermctlKit"]),
        .testTarget(name: "agtermctlKitTests", dependencies: ["agtermctlKit", "agtermctl", "session-wait-watchdog-probe"]),
        .target(name: "AgtermServerKit", dependencies: ["agtermCore"]),
        .executableTarget(
            name: "agterm-server",
            dependencies: ["AgtermServerKit", "agtermCore", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
        .testTarget(
            name: "AgtermServerTests",
            dependencies: ["AgtermServerKit", "agterm-server", "agtermctlKit", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
    ],
    swiftLanguageModes: [.v6]
)

#if os(Linux)
// Foundation's attributed Markdown parser is Darwin only; agterm-server parses with swift-markdown instead
package.dependencies.append(.package(url: "https://github.com/swiftlang/swift-markdown", exact: "0.8.0"))
package.targets[0].dependencies.append(.product(name: "Markdown", package: "swift-markdown"))
#endif

#if os(macOS)
package.products.append(.executable(name: "agterm-session-host", targets: ["agterm-session-host"]))
package.products.append(.executable(name: "agterm-automations", targets: ["agterm-automations"]))
package.products.append(.library(name: "RouterServer", targets: ["RouterServer"]))
package.dependencies += [
    .package(url: "https://github.com/apple/swift-nio", from: "2.80.0"),
    .package(url: "https://github.com/apple/swift-nio-ssl", from: "2.30.0"),
    .package(url: "https://github.com/apple/swift-certificates", from: "1.8.0"),
    .package(url: "https://github.com/apple/swift-crypto", "3.12.3"..<"6.0.0"),
    .package(url: "https://github.com/apple/swift-asn1", from: "1.1.0"),
]
package.targets += [
    // The router for *.localhost names; agtermCore holds its host-free rules (Router/).
    .target(name: "RouterServer", dependencies: [
        "agtermCore",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOHTTP1", package: "swift-nio"),
        .product(name: "NIOTLS", package: "swift-nio"),
        .product(name: "NIOSSL", package: "swift-nio-ssl"),
        .product(name: "X509", package: "swift-certificates"),
        .product(name: "Crypto", package: "swift-crypto"),
        .product(name: "SwiftASN1", package: "swift-asn1"),
    ]),
    .testTarget(name: "RouterServerTests", dependencies: ["RouterServer"]),
    // The scheduler behind automation.*; agtermCore holds its host-free rules (Automations/).
    .target(name: "AutomationsRuntime", dependencies: ["agtermCore", "ClaudeUsage"]),
    .executableTarget(name: "agterm-automations", dependencies: ["AutomationsRuntime"]),
    .testTarget(name: "AutomationsRuntimeTests", dependencies: ["AutomationsRuntime", "agterm-automations"]),
    .target(name: "SessionHostTrampoline"),
    .target(name: "SessionHostRuntime", dependencies: ["SessionHostTrampoline", "AgtermResponsibility", "agtermCore"]),
    .executableTarget(name: "agterm-session-host", dependencies: ["SessionHostRuntime"]),
    // The fixtures need a socket client they can copy into a test bundle, which /usr/bin/nc
    // cannot be (see the target's own comment).
    .executableTarget(name: "session-host-test-client"),
    .executableTarget(name: "session-host-pty-probe"),
    .testTarget(name: "SessionHostRuntimeTests",
                dependencies: ["SessionHostRuntime", "agterm-session-host", "session-host-test-client",
                               "session-host-pty-probe"]),
]
#endif
