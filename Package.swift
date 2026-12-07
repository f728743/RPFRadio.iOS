// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RadioSchedule",
    platforms: [.macOS(.v13), .iOS(.v17)],
    targets: [
        .target(name: "RadioSchedule", path: "RPFRadio.iOS/RadioCore"),
        .testTarget(name: "RadioScheduleTests", dependencies: ["RadioSchedule"], path: "Tests"),
    ],
)
