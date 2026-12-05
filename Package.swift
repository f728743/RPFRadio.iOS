// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RadioSchedule",
    platforms: [.macOS(.v13), .iOS(.v17)],
    targets: [
        .target(name: "RadioSchedule", path: "RPFRadio.iOS",
                exclude: ["Assets.xcassets", "ContentView.swift", "MyApp.swift", "Player.swift"],
                sources: ["Radio.swift", "ProgrammeRules.swift", "Library.swift", "Fragments.swift"]),
        .testTarget(name: "RadioScheduleTests", dependencies: ["RadioSchedule"], path: "Tests"),
    ],
)
