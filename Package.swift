// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacTR",
    platforms: [
        .macOS(.v26)
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.0.0"),
    ],
    targets: [
        .systemLibrary(
            name: "CLibUSB",
            pkgConfig: "libusb-1.0",
            providers: [.brew(["libusb"])]
        ),
        .target(
            name: "CThermalSensor",
            path: "Sources/CThermalSensor",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation"),
            ]
        ),
        .executableTarget(
            name: "MacTR",
            dependencies: [
                "CLibUSB",
                "CThermalSensor",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/MacTR",
            swiftSettings: [
                .unsafeFlags(["-I/opt/homebrew/include/libusb-1.0"]),
            ],
            linkerSettings: [
                .unsafeFlags(["-L/opt/homebrew/lib"]),
                // macOS kills a program that asks for Calendar access without saying why.
                // The .app bundle has this in Info.plist; a plain `swift build` needs it embedded.
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                              "-Xlinker", "\(Context.packageDirectory)/Sources/MacTR/Resources/UsageDescriptions.plist"]),
                .linkedLibrary("usb-1.0"),
            ]
        ),
    ]
)
