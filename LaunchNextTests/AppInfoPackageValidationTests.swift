import Foundation
import XCTest

// AppInfo.swift and ApplicationDiscovery.swift are compiled into this target
// directly through explicit entries in project.pbxproj, so these tests cover
// the production validation and scanner logic.
final class AppInfoPackageValidationTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LaunchNext-AppInfoPackageValidationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempRoot = root
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        tempRoot = nil
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func writeInfoPlist(_ dict: [String: Any], at relativePath: String) throws -> URL {
        let plistURL = tempRoot.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: plistURL)
        return plistURL
    }

    private func makeStandardApp(
        named name: String,
        bundleIdentifier: String? = "com.example.app",
        extraKeys: [String: Any] = [:]
    ) throws -> URL {
        let appURL = tempRoot.appendingPathComponent(name, isDirectory: true)
        var plist = extraKeys
        if let bundleIdentifier {
            plist["CFBundleIdentifier"] = bundleIdentifier
        }
        _ = try writeInfoPlist(plist, at: "\(name)/Contents/Info.plist")
        return appURL
    }

    // MARK: - Rejection Cases

    func testRejectsEmptyDotAppDirectory() throws {
        let emptyApp = tempRoot.appendingPathComponent("nmap.app", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyApp, withIntermediateDirectories: true)

        XCTAssertFalse(AppInfo.isApplicationPackage(at: emptyApp))
    }

    func testRejectsCommandLineToolDotAppWithoutInfoPlist() throws {
        let cliApp = tempRoot.appendingPathComponent("nping.app", isDirectory: true)
        let binaryURL = cliApp.appendingPathComponent("Contents/MacOS/nping")
        try FileManager.default.createDirectory(at: binaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: binaryURL)

        XCTAssertFalse(AppInfo.isApplicationPackage(at: cliApp))
    }

    func testRejectsDotAppWithInfoPlistMissingBundleIdentifier() throws {
        let fakeApp = try makeStandardApp(
            named: "FakeNoId.app",
            bundleIdentifier: nil,
            extraKeys: ["CFBundleName": "FakeNoId"]
        )

        XCTAssertFalse(AppInfo.isApplicationPackage(at: fakeApp))
    }

    func testRejectsDotAppWithWhitespaceOnlyBundleIdentifier() throws {
        let emptyIdApp = try makeStandardApp(
            named: "EmptyId.app",
            bundleIdentifier: "   \n\t  ",
            extraKeys: ["CFBundleName": "EmptyId"]
        )

        XCTAssertFalse(AppInfo.isApplicationPackage(at: emptyIdApp))
    }

    func testRejectsRegularFileEndingInDotApp() throws {
        let fileURL = tempRoot.appendingPathComponent("NotADir.app")
        try Data("not a bundle".utf8).write(to: fileURL)

        XCTAssertFalse(AppInfo.isApplicationPackage(at: fileURL))
    }

    func testRejectsBrokenSymlinkEndingInDotApp() throws {
        let brokenLink = tempRoot.appendingPathComponent("BrokenApp.app")
        try FileManager.default.createSymbolicLink(
            atPath: brokenLink.path,
            withDestinationPath: tempRoot.appendingPathComponent("MissingTarget.app").path
        )

        XCTAssertFalse(AppInfo.isApplicationPackage(at: brokenLink))
    }

    func testRejectsNonAppBundlePackage() throws {
        let bundleURL = tempRoot.appendingPathComponent("Plugin.bundle", isDirectory: true)
        _ = try writeInfoPlist(
            ["CFBundleIdentifier": "com.example.plugin", "CFBundlePackageType": "BNDL"],
            at: "Plugin.bundle/Contents/Info.plist"
        )

        XCTAssertFalse(AppInfo.isApplicationPackage(at: bundleURL))
    }

    // MARK: - Acceptance Cases

    func testAcceptsStandardMacOSAppBundle() throws {
        let realApp = try makeStandardApp(
            named: "RealApp.app",
            bundleIdentifier: "com.example.realapp",
            extraKeys: [
                "CFBundlePackageType": "APPL",
                "CFBundleExecutable": "RealApp"
            ]
        )

        XCTAssertTrue(AppInfo.isApplicationPackage(at: realApp))
    }

    func testAcceptsAppBundleWithNonAPPLPackageType() throws {
        // System apps such as /System/Applications/Passwords.app use "XPC!",
        // and some wrapped iOS apps omit CFBundlePackageType entirely.
        let xpcApp = try makeStandardApp(
            named: "PasswordsLike.app",
            bundleIdentifier: "com.example.passwords",
            extraKeys: ["CFBundlePackageType": "XPC!"]
        )
        let omittedTypeApp = try makeStandardApp(
            named: "OmittedType.app",
            bundleIdentifier: "com.example.omitted"
        )

        XCTAssertTrue(AppInfo.isApplicationPackage(at: xpcApp))
        XCTAssertTrue(AppInfo.isApplicationPackage(at: omittedTypeApp))
    }

    func testAcceptsFlatIOSStyleAppBundle() throws {
        let flatApp = tempRoot.appendingPathComponent("FlatApp.app", isDirectory: true)
        _ = try writeInfoPlist(
            ["CFBundleIdentifier": "com.example.flatapp"],
            at: "FlatApp.app/Info.plist"
        )

        XCTAssertTrue(AppInfo.isApplicationPackage(at: flatApp))
    }

    func testAcceptsSymlinkToValidAppBundle() throws {
        let realApp = try makeStandardApp(named: "RealApp.app", bundleIdentifier: "com.example.realapp")
        let symlinkApp = tempRoot.appendingPathComponent("SymlinkApp.app")
        try FileManager.default.createSymbolicLink(at: symlinkApp, withDestinationURL: realApp)

        XCTAssertTrue(AppInfo.isApplicationPackage(at: symlinkApp))
    }

    // MARK: - End-to-End Discovery Filtering

    func testDiscoveryScannerFiltersBogusDotAppFoldersWhileKeepingValidApps() throws {
        let scanRoot = tempRoot.appendingPathComponent("Applications", isDirectory: true)
        let externalRoot = tempRoot.appendingPathComponent("External", isDirectory: true)
        try FileManager.default.createDirectory(at: scanRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)

        // Bogus .app entries matching #297
        let emptyNmap = scanRoot.appendingPathComponent("nmap.app", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyNmap, withIntermediateDirectories: true)

        let cliNping = scanRoot.appendingPathComponent("nping.app/Contents/MacOS/nping")
        try FileManager.default.createDirectory(at: cliNping.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: cliNping)

        _ = try writeInfoPlist(
            ["CFBundleName": "FakeNoId"],
            at: "Applications/FakeNoId.app/Contents/Info.plist"
        )

        try Data("plain file".utf8).write(to: scanRoot.appendingPathComponent("NotADir.app"))

        try FileManager.default.createSymbolicLink(
            atPath: scanRoot.appendingPathComponent("BrokenApp.app").path,
            withDestinationPath: externalRoot.appendingPathComponent("DoesNotExist.app").path
        )

        // Valid .app entries
        _ = try writeInfoPlist(
            ["CFBundleIdentifier": "org.insecure.Zenmap", "CFBundlePackageType": "APPL"],
            at: "Applications/Zenmap.app/Contents/Info.plist"
        )
        _ = try writeInfoPlist(
            ["CFBundleIdentifier": "com.example.flatapp"],
            at: "Applications/FlatApp.app/Info.plist"
        )
        let linkedTarget = externalRoot.appendingPathComponent("LinkedApp.app", isDirectory: true)
        _ = try writeInfoPlist(
            ["CFBundleIdentifier": "com.example.linkedapp"],
            at: "External/LinkedApp.app/Contents/Info.plist"
        )
        try FileManager.default.createSymbolicLink(
            at: scanRoot.appendingPathComponent("LinkedApp.app"),
            withDestinationURL: linkedTarget
        )

        let snapshot = ApplicationDiscoveryScanner.scan(
            sourcePaths: [scanRoot.path],
            customSourcePaths: [],
            savedPaths: [],
            previousIndex: ApplicationDiscoveryIndex(),
            isValidApplication: AppInfo.isApplicationPackage
        )

        let discoveredNames = Set(snapshot.applicationURLs.map(\.lastPathComponent))
        XCTAssertEqual(discoveredNames, ["Zenmap.app", "FlatApp.app", "LinkedApp.app"])
    }
}
