// swift-tools-version: 6.0
import PackageDescription
import Foundation
let sdkProcess = Process()
let sdkOutput = Pipe()
sdkProcess.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
sdkProcess.arguments = ["--sdk", "macosx", "--show-sdk-path"]
sdkProcess.standardOutput = sdkOutput
try sdkProcess.run()
let sdkPath = String(decoding: sdkOutput.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
sdkProcess.waitUntilExit()
precondition(sdkProcess.terminationStatus == 0 && !sdkPath.isEmpty, "macOS SDK is required")
// Distribution binaries never contain the file-mutating compatibility driver.
let distribution = ProcessInfo.processInfo.environment["KANGAROO_DISTRIBUTION"] == "1"
let appSources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Sources/KangarooNative")
let checks = try FileManager.default.contentsOfDirectory(atPath: appSources.path)
    .filter { $0.hasSuffix("Checks.swift") }.sorted()
let package = Package(name: "KangarooNative", platforms: [.macOS(.v13)], products: [
    .library(name: "KangarooCore", targets: ["KangarooCore"]),
    .executable(name: "KangarooNative", targets: ["KangarooNative"])
], dependencies: [
    .package(url: "https://github.com/mgriebling/SwiftMath.git", exact: "1.7.3"),
    .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0")
], targets: [
    .systemLibrary(name: "NativeSQLite"),
    .target(name: "NativeHTML", cSettings: [.unsafeFlags(["-I", sdkPath + "/usr/include/libxml2"])], linkerSettings: [.linkedLibrary("xml2")]),
    .target(name: "KangarooCore", dependencies: ["NativeHTML", "NativeSQLite", .product(name: "Markdown", package: "swift-markdown")], resources: [.process("Resources")]),
    .executableTarget(name: "KangarooNative", dependencies: ["KangarooCore", .product(name: "SwiftMath", package: "SwiftMath")],
        exclude: distribution ? checks : [],
        swiftSettings: distribution ? [.define("KANGAROO_DISTRIBUTION")] : []),
    .executableTarget(name: "KangarooCoreChecks", dependencies: ["KangarooCore"], path: "Checks", exclude: ["Fixtures"])
], swiftLanguageModes: [.v5])
