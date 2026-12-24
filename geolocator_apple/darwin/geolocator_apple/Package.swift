// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription
import Foundation

// Telosnex: leave out the iOS `requestAlwaysAuthorization` call by default. The
// app asks only for "when in use", and App Store checks can reject the call
// without an "Always" text (ITMS-90683). An environment variable is not safe for
// the default: Xcode can keep an old result of this file and ignore it.
//   BYPASS_PERMISSION_LOCATION_ALWAYS=0 flutter build ios   # keeps the call
let bypassLocationAlways = ProcessInfo.processInfo.environment["BYPASS_PERMISSION_LOCATION_ALWAYS"] == "0" ? "0" : "1"

let package = Package(
    name: "geolocator_apple",
    platforms: [
        .iOS("11.0"),
        .macOS("10.11")
    ],
    products: [
        .library(name: "geolocator-apple", targets: ["geolocator_apple"])
    ],
    dependencies: [],
    targets: [
        .target(
            name: "geolocator_apple",
            dependencies: [],
            resources: [
                .process("PrivacyInfo.xcprivacy")
            ],
            publicHeadersPath: "include/geolocator_apple",
            cSettings: [
                .headerSearchPath("include/geolocator_apple"),
                .define("BYPASS_PERMISSION_LOCATION_ALWAYS", to: bypassLocationAlways)
            ]
        )
    ]
)
