// swift-tools-version:6.4
import PackageDescription

// The engine is NIO channel handlers, written against Swift 5 checking: NIO's
// handler protocols are not Sendable, and Swift 6 checking would push every
// handler behind wrappers that only restate the event loop's own guarantee.
let engineSettings: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "ProxySwitch",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "ProxySwitchCore", targets: ["ProxySwitchCore"]),
        .library(name: "ProxySwitchEngine", targets: ["ProxySwitchEngine"]),
        .library(name: "ProxySwitchApplication", targets: ["ProxySwitchApplication"]),
        .executable(name: "pxs", targets: ["pxs"]),
        .executable(name: "ProxySwitchApp", targets: ["ProxySwitchApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.38.1"),
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.22.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "4.5.2"..<"5.0.0"),
        .package(url: "https://github.com/apple/swift-asn1.git", from: "1.7.6"),
    ],
    targets: [
        // No AppKit, SwiftUI, Network or NIO here: the file system arrives through
        // the FileSystem protocol, so the whole target runs under swift test with fakes.
        // Language decides Korean or English once, for the app and the engine alike.
        .target(name: "ProxySwitchCore"),
        .target(
            name: "ProxySwitchEngine",
            dependencies: [
                "ProxySwitchCore",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOTLS", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
            ],
            swiftSettings: engineSettings
        ),
        // The use cases and the ports they run on: no NIO, AppKit, SwiftUI,
        // sockets or real adapters. Processes, commands, files, HTTP, time, the
        // keychain, PATH folders and network changes arrive through protocols.
        // AppSetup/ holds the use cases only the app runs: certificate setup and
        // the pxs links. Paths.swift stays at the folder's top: scripts/bundle.sh
        // reads the bundle ID there. Controller/ is one actor: its state and
        // serial execution live in Controller.swift, each use case in a
        // Controller+<UseCase>.swift extension.
        .target(
            name: "ProxySwitchApplication",
            dependencies: ["ProxySwitchCore"]
        ),
        // The control socket and its protocol (Inbound), the real ports behind
        // those protocols (Outbound) and the production wiring (Wiring). The app, pxs and the smoke hosts
        // link it; render-states draws from made-up data and must not.
        .target(
            name: "ProxySwitchAdapters",
            dependencies: ["ProxySwitchApplication", "ProxySwitchCore"]
        ),
        // The pxs command line: arguments, exit codes, `pxs host` and the real
        // CLI wiring. Kept out of the app: only pxs and pxs-smoke-host link it.
        .target(
            name: "ProxySwitchCLI",
            dependencies: ["ProxySwitchAdapters", "ProxySwitchApplication", "ProxySwitchCore"]
        ),
        .executableTarget(
            name: "pxs",
            dependencies: ["ProxySwitchEngine", "ProxySwitchCLI", "ProxySwitchAdapters", "ProxySwitchApplication"],
            swiftSettings: engineSettings
        ),
        // What the app shows, computed without AppKit or SwiftUI so it runs
        // under swift test: icon states, status lines, rule rows, forms,
        // onboarding steps, notifications, the import preview. Every sentence is
        // in Copy, Korean and English side by side.
        .target(
            name: "ProxySwitchPresentation",
            dependencies: ["ProxySwitchApplication", "ProxySwitchCore"]
        ),
        // The SwiftUI screens, drawn by the app and by render-states alike.
        // No NIO: the engine runs as the bundled pxs.
        .target(
            name: "ProxySwitchUI",
            dependencies: ["ProxySwitchPresentation", "ProxySwitchApplication", "ProxySwitchCore"]
        ),
        // The app's AppKit side: menu-bar item, panel and onboarding window
        // (Inbound), keychain, notifications and login item (Outbound), and
        // AppAssembly (Wiring). Assembled by ProxySwitchApp for real and by the
        // test-only proxy-switch-app-smoke with a temporary folder.
        .target(
            name: "ProxySwitchShell",
            dependencies: ["ProxySwitchUI", "ProxySwitchPresentation", "ProxySwitchAdapters", "ProxySwitchApplication", "ProxySwitchCore"]
        ),
        .executableTarget(
            name: "ProxySwitchApp",
            dependencies: ["ProxySwitchShell", "ProxySwitchApplication"]
        ),
        // Test-only: the app's real wiring on a temporary settings folder, an
        // in-memory networksetup and a trust reader that says yes. Never bundled.
        .executableTarget(
            name: "proxy-switch-app-smoke",
            dependencies: ["ProxySwitchShell", "ProxySwitchPresentation", "ProxySwitchAdapters", "ProxySwitchApplication", "ProxySwitchCore"],
            path: "tests/ProxySwitchAppSmoke"
        ),
        // Draws the panel's states as PNGs from made-up data, in Korean or
        // English (--language), for design review.
        .executableTarget(
            name: "render-states",
            dependencies: ["ProxySwitchUI", "ProxySwitchPresentation", "ProxySwitchApplication", "ProxySwitchCore"]
        ),
        // Writes every page the engine draws (error pages, the phone's pages)
        // as .html files from made-up data, in Korean or English
        // (--language), for design review. Not a product: never bundled.
        .executableTarget(
            name: "render-pages",
            dependencies: ["ProxySwitchEngine", "ProxySwitchCore"],
            swiftSettings: engineSettings
        ),
        // Test-only: `pxs host --foreground` assembled with a fake system
        // proxy, for the socket and CLI smoke run. Never part of a bundle.
        .executableTarget(
            name: "pxs-smoke-host",
            dependencies: ["ProxySwitchCLI", "ProxySwitchAdapters", "ProxySwitchApplication", "ProxySwitchCore"],
            path: "tests/ProxySwitchPortsAndAdaptersTests/SmokeHost"
        ),
        .testTarget(
            name: "ProxySwitchCoreTests",
            dependencies: ["ProxySwitchCore"],
            // Lowercase: on a case-insensitive disk Tests/ would
            // open the same folder under a name git does not record.
            path: "tests/ProxySwitchCoreTests"
        ),
        .testTarget(
            name: "ProxySwitchEngineTests",
            dependencies: [
                "ProxySwitchEngine",
                "ProxySwitchCore",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Crypto", package: "swift-crypto"),
            ],
            path: "tests/ProxySwitchEngineTests",
            swiftSettings: engineSettings
        ),
        // The use cases, the adapters and the CLI in one target, one folder
        // each (Application, Adapters, CLI), so they share the rig and fakes
        // in Support.swift. The engine is linked only to compare its exit
        // codes and PAC path with the Application target's copies.
        .testTarget(
            name: "ProxySwitchPortsAndAdaptersTests",
            dependencies: ["ProxySwitchApplication", "ProxySwitchAdapters", "ProxySwitchCLI", "ProxySwitchCore", "ProxySwitchEngine"],
            path: "tests/ProxySwitchPortsAndAdaptersTests",
            exclude: ["SmokeHost"]
        ),
        // The keychain store's steps over a fake keychain; reads the login
        // keychain's reference only, never its items or trust.
        .testTarget(
            name: "ProxySwitchShellTests",
            dependencies: ["ProxySwitchShell", "ProxySwitchAdapters", "ProxySwitchApplication"],
            path: "tests/ProxySwitchShellTests"
        ),
        // The panel's store without drawing: what a screen shows as state changes.
        .testTarget(
            name: "ProxySwitchUITests",
            dependencies: ["ProxySwitchUI", "ProxySwitchPresentation", "ProxySwitchApplication", "ProxySwitchCore"],
            path: "tests/ProxySwitchUITests"
        ),
        .testTarget(
            name: "ProxySwitchPresentationTests",
            // The engine is linked only to hold the request log's words against its failure codes.
            dependencies: ["ProxySwitchPresentation", "ProxySwitchApplication", "ProxySwitchCore", "ProxySwitchEngine"],
            path: "tests/ProxySwitchPresentationTests"
        ),
    ]
)
