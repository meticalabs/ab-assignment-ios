// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ab-assignment-ios",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "ABAssignmentKit", targets: ["ABAssignmentKit"])
    ],
    targets: [
        .target(
            name: "ABAssignmentKit",
            path: "Sources/ABAssignmentKit",
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(
            name: "ABAssignmentKitTests",
            dependencies: ["ABAssignmentKit"],
            path: "Tests/ABAssignmentKitTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
