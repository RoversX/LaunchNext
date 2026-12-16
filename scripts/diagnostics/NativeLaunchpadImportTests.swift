import Foundation
import SQLite3
import SwiftData

private func writeNativeDatabase(_ input: URL, _ rows: String) throws {
    var db: OpaquePointer?
    guard sqlite3_open(input.path, &db) == SQLITE_OK else { throw TestFailure(description: "open fixture database") }
    defer { sqlite3_close(db) }
    let schema = """
        CREATE TABLE apps(item_id INTEGER, title TEXT, bundleid TEXT, storeid TEXT);
        CREATE TABLE groups(item_id INTEGER, title TEXT);
        CREATE TABLE items(uuid TEXT, flags INTEGER, type INTEGER, parent_id INTEGER, ordering INTEGER);
        """
    guard sqlite3_exec(db, schema + rows, nil, nil, nil) == SQLITE_OK else {
        throw TestFailure(description: String(cString: sqlite3_errmsg(db)))
    }
}

// Run the real asynchronous Settings import entry point while servicing the
// fixture's main run loop (including its background scan completions).
private func runArchiveImport(_ store: ProbeStore, _ url: URL) throws -> (success: Bool, message: String) {
    var result: (success: Bool, message: String)?
    let task = Task { @MainActor in result = await store.importFromLegacyLaunchpadArchive(url: url) }
    let deadline = Date().addingTimeInterval(15)
    while result == nil && Date() < deadline {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    guard let result else {
        task.cancel()
        throw TestFailure(description: "native layout import timed out")
    }
    return result
}

func testNativeImportSourceResolution(_ root: URL) throws {
    let fixture = try Fixture(root: root, name: "native-import-sources")
    defer { fixture.discoveryDefaults.removePersistentDomain(forName: fixture.defaultsSuiteName) }
    let custom = fixture.directory.appendingPathComponent("Custom")
    let installer = fixture.directory.appendingPathComponent("Installer")
    let local = fixture.source.appendingPathComponent("Chat.app")
    let customOnly = custom.appendingPathComponent("CustomTool.app")
    let nested = fixture.source.appendingPathComponent("Archive/Chat.app")

    for url in [local, nested, custom.appendingPathComponent("Chat.app"), customOnly,
                installer.appendingPathComponent("Chat.app"), installer.appendingPathComponent("ExternalOnly.app")] {
        try fixture.createApp(url)
    }

    let store = fixture.store()
    store.customAppSourcePaths = [custom.path]
    store.performInitialScanIfNeeded()
    try finishScan(store)
    let context = store.modelContext!
    let index = NativeLaunchpadAppIndex(sourcePaths: [fixture.source.path, custom.path], customSourcePaths: [custom.path],
                                       savedPathOrder: [], previousIndex: ApplicationDiscoveryIndex())
    let importer = NativeLaunchpadImporter(modelContext: context, applications: index)
    let input = fixture.directory.appendingPathComponent("legacy.db")
    try writeNativeDatabase(input, """
        INSERT INTO groups VALUES(3,'Imported');
        INSERT INTO items(rowid,type,parent_id,ordering)
          VALUES(2,3,1,0),(3,2,2,0),(4,3,3,0),(5,4,4,0),(6,4,4,1),(7,4,4,2),
                (8,4,4,3),(9,4,4,4),(10,4,2,1),(11,4,2,2);
        INSERT INTO apps VALUES
          (5,'Chat','test.reconciliation.Chat',NULL),
          (6,'CustomTool','test.reconciliation.CustomTool',NULL),
          (7,'Visible','',NULL),
          (8,'Chat',NULL,NULL),
          (9,'Visible','test.reconciliation.Different',NULL),
          (10,'ExternalOnly','test.reconciliation.ExternalOnly',NULL),
          (11,'SavedTop','test.reconciliation.SavedTop',NULL);
        """)
    let result = try importer.importFromDatabasePath(input.path)
    try expect(result.failedApps.sorted() == ["Chat", "ExternalOnly", "Visible"],
               "ambiguous title, external-only ID or unrelated same-name app was imported")
    let expected = [local, customOnly, fixture.source.appendingPathComponent("Visible.app")].map {
        $0.resolvingSymlinksInPath().standardizedFileURL.path
    }
    let imported = try savedLayout(store)
    let folder = imported.first { $0.kind == "folder" }
    try expect(folder?.page == 0 && folder?.position == 0 && folder?.folderApps == expected,
               "import did not retain the preferred installed copies in their original folder")
    let top = fixture.restricted.appendingPathComponent("SavedTop.app").resolvingSymlinksInPath().standardizedFileURL.path
    try expect(imported.contains { $0.position == 1 && $0.kind == "empty" } &&
               imported.contains { $0.position == 2 && $0.app == top },
               "unresolved item changed another app's imported slot")

    store.applyImportedLayout()
    store.rescan()
    try finishScan(store)
    try expect(store.folders.first { $0.name == "Imported" }?.apps.map(\.url.path) == expected,
               "the first layout reconciliation displaced an imported folder member")

}

func testInvalidNativeImportPreservesLayout(_ root: URL) throws {
    let fixture = try Fixture(root: root, name: "unrecognized-native-layout")
    let store = try fixture.seedLayout()
    let before = try savedLayout(store)
    let appRecord = "INSERT INTO apps VALUES (5,'Visible','test.reconciliation.Visible',NULL);"
    let invalidLayouts = [
        appRecord + "INSERT INTO items(rowid,type,parent_id,ordering) VALUES (2,3,99,0),(5,4,2,0);",
        appRecord + "INSERT INTO items(rowid,type,parent_id,ordering) VALUES (2,3,1,0),(5,99,2,0);",
        "INSERT INTO items(rowid,type,parent_id,ordering) VALUES (2,3,1,0),(3,2,2,0);",
        "INSERT INTO items(rowid,type,parent_id,ordering) VALUES (2,3,1,0),(5,4,2,0);" +
            "INSERT INTO apps VALUES (5,'Visible','test.reconciliation.NotInstalled',NULL);"
    ]
    for (index, rows) in invalidLayouts.enumerated() {
        let url = fixture.directory.appendingPathComponent("invalid-\(index).db")
        try writeNativeDatabase(url, rows)
        let result = try runArchiveImport(store, url)
        let after = try savedLayout(store)
        try expect(!result.success && after == before, "invalid layout \(index) succeeded or replaced saved rows")
    }
}

func testNativeImportAliasesAndPartialCoverage(_ root: URL) throws {
    let fixture = try Fixture(root: root, name: "native-alias-partial")
    defer { fixture.restorePermissions() }
    let installed = fixture.directory.appendingPathComponent("External/Browser.app")
    let remote = fixture.directory.appendingPathComponent("External/Remote.app")
    let backup = fixture.source.appendingPathComponent("Archive/Browser.app")
    for url in [installed, remote, backup] { try fixture.createApp(url) }

    let alias = fixture.source.appendingPathComponent("Browser.app")
    try fixture.fileManager.createSymbolicLink(at: alias, withDestinationURL: installed)
    try fixture.fileManager.createSymbolicLink(at: fixture.restricted.appendingPathComponent("Remote.app"),
                                              withDestinationURL: remote)
    let store = fixture.store()
    store.performInitialScanIfNeeded()
    try finishScan(store)
    let installedPath = installed.resolvingSymlinksInPath().standardizedFileURL.path
    guard let at = store.apps.firstIndex(where: { $0.url.resolvingSymlinksInPath().standardizedFileURL.path == installedPath }) else {
        throw TestFailure(description: "initial scan missed installed browser")
    }
    store.apps[at] = AppInfo(name: "Browser", url: alias)
    store.items = store.apps.map(LaunchpadItem.app)
    store.saveAllOrder()
    store.rescan()
    try finishScan(store)
    try expect(store.apps.contains { $0.url.path == alias.path }, "control scan did not preserve the existing link path")

    try fixture.fileManager.setAttributes([.posixPermissions: 0o111], ofItemAtPath: fixture.restricted.path)
    try expect(!fixture.fileManager.isReadableFile(atPath: fixture.restricted.path) &&
               fixture.fileManager.fileExists(atPath: fixture.restricted.appendingPathComponent("Remote.app").path),
               "expected an unlistable but traversable source directory")
    let db = fixture.directory.appendingPathComponent("linked.db")
    try writeNativeDatabase(db, """
        INSERT INTO groups VALUES (3,'Imported');
        INSERT INTO items(rowid,type,parent_id,ordering) VALUES
          (2,3,1,0),(3,2,2,0),(4,3,3,0),(5,4,4,0),(6,4,4,1),(7,4,2,1);
        INSERT INTO apps VALUES (5,'Browser','test.reconciliation.Browser',NULL),
                                (6,'Remote','test.reconciliation.Remote',NULL),
                                (7,'SavedTop','test.reconciliation.SavedTop',NULL);
        """)
    let result = try runArchiveImport(store, db)
    try expect(result.success, "import failed: \(result.message)")
    try finishScan(store)
    let members = store.folders.first { $0.name == "Imported" }?.apps.map(\.url.path)
    let remotePath = remote.resolvingSymlinksInPath().standardizedFileURL.path
    let topPath = fixture.restricted.appendingPathComponent("SavedTop.app").resolvingSymlinksInPath().standardizedFileURL.path
    let saved = try savedLayout(store)
    try expect(members == [alias.path, remotePath], "linked entry lost source priority, path spelling or known origin")
    try expect(saved.contains { $0.kind == "folder" && $0.folderApps == members && $0.position == 0 } &&
               saved.contains { $0.position == 1 && $0.app == topPath },
               "reconciliation lost imported folder membership or a partially accessible app's slot")
}

func testNativeImportReplacementOrdering(_ root: URL) throws {
    let fixture = try Fixture(root: root, name: "native-import-ordering")
    let store = try fixture.seedLayout()
    let old = fixture.directory.appendingPathComponent("old.db")
    let new = fixture.directory.appendingPathComponent("new.db")
    for (url, title) in [(old, "Older"), (new, "Newer")] {
        try writeNativeDatabase(url, """
            INSERT INTO groups VALUES (3,'\(title)');
            INSERT INTO items(rowid,type,parent_id,ordering) VALUES (2,3,1,0),(3,2,2,0),(4,3,3,0),(5,4,4,0);
            INSERT INTO apps VALUES (5,'Visible','test.reconciliation.Visible',NULL);
            """)
    }
    var presetLayout: [SavedSlot]?
    store.afterNativeImportScan = {
        store.afterNativeImportScan = nil
        if store.applyMacOS26PresetLayout() { presetLayout = try? savedLayout(store) }
    }
    let supersededByPreset = try runArchiveImport(store, old)
    let actual = try savedLayout(store)
    try expect(!supersededByPreset.success && actual == presetLayout, "a pending import overwrote the newer preset")

    var newerSucceeded = false
    store.afterNativeImportScan = {
        store.afterNativeImportScan = nil
        newerSucceeded = await store.importFromLegacyLaunchpadArchive(url: new).success
    }
    let supersededByImport = try runArchiveImport(store, old)
    try finishScan(store)
    let names = try savedLayout(store).compactMap(\.folderName)
    try expect(!supersededByImport.success && newerSucceeded && names == ["Newer"],
               "an older import replaced a newer import")
}

private func folderArchive(_ fixture: Fixture, app: String = "Visible") throws -> URL {
    let url = fixture.directory.appendingPathComponent("folder.db")
    try writeNativeDatabase(url, """
        INSERT INTO groups VALUES (3,'Imported');
        INSERT INTO items(rowid,type,parent_id,ordering) VALUES (2,3,1,0),(3,2,2,0),(4,3,3,0),(5,4,4,0);
        INSERT INTO apps VALUES (5,'\(app)','test.reconciliation.\(app)',NULL);
        """)
    return url
}

func testNativeImportGridEdit(_ root: URL) throws {
    let fixture = try Fixture(root: root, name: "native-grid-edit")
    let store = try fixture.seedLayout()
    var edited: [SavedSlot]?
    store.afterNativeImportScan = {
        store.afterNativeImportScan = nil
        store.reorderGridItem(from: 0, to: 2)
        edited = try? savedLayout(store)
    }
    let result = try runArchiveImport(store, folderArchive(fixture))
    try finishScan(store)
    let saved = try savedLayout(store)
    try expect(edited?.last?.app == fixture.originalLayout.first?.app && edited != fixture.originalLayout,
               "control reorder did not change the layout")
    try expect(!result.success && saved == edited, "native import overwrote a newer grid edit")
}

func testNativeImportFolderEdit(_ root: URL) throws {
    let fixture = try Fixture(root: root, name: "native-folder-edit")
    let store = try fixture.seedLayout()
    let db = try folderArchive(fixture)
    store.afterNativeImportScan = {
        store.afterNativeImportScan = nil
        store.folders[0].name = "Edited"
        store.saveAllOrder()
    }
    let result = try runArchiveImport(store, db)
    try finishScan(store)
    let saved = try savedLayout(store)
    try expect(!result.success && saved.compactMap(\.folderName) == ["Edited"],
               "an import overwrote a rename that kept the same folder ID")
    store.afterNativeImportScan = {
        store.afterNativeImportScan = nil
        store.saveAllOrder()
    }
    let retry = try runArchiveImport(store, db)
    try finishScan(store)
    try expect(retry.success, "saving an unchanged layout blocked a new import")
}

func testNativeImportHiddenCopies(_ root: URL) throws {
    let fixture = try Fixture(root: root, name: "native-hidden")
    let store = try fixture.seedLayout()
    let db = try folderArchive(fixture)
    try expect(store.hideApp(atPath: fixture.originalLayout[0].app!), "could not hide primary copy")
    let before = try savedLayout(store)
    let hiddenOnly = try runArchiveImport(store, db)
    try finishScan(store)
    let after = try savedLayout(store)
    let nested = fixture.restricted.appendingPathComponent("Visible.app")
    try fixture.createApp(nested)
    let result = try runArchiveImport(store, db)
    try finishScan(store)
    let folder = try savedLayout(store).first { $0.folderName == "Imported" }
    try expect(result.success && folder?.folderApps == [nested.resolvingSymlinksInPath().path],
               "hidden copy displaced a visible folder member")
    try expect(!hiddenOnly.success && after == before, "hidden-only match replaced saved rows")
}

func testNativeImportStaleMatch(_ root: URL, replaced: Bool) throws {
    let fixture = try Fixture(root: root, name: "native-stale-\(replaced)")
    let store = try fixture.seedLayout()
    let app = fixture.source.appendingPathComponent("Visible.app")
    var change: Result<Void, Error>?
    store.afterNativeImportScan = {
        store.afterNativeImportScan = nil
        change = Result {
            if replaced {
                let info = app.appendingPathComponent("Contents/Info.plist")
                let plist = ["CFBundleIdentifier": "test.reconciliation.Replacement",
                             "CFBundleName": "Visible", "CFBundlePackageType": "APPL"]
                try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                    .write(to: info, options: .atomic)
            } else {
                try fixture.fileManager.removeItem(at: app)
            }
        }
    }
    let result = try runArchiveImport(store, folderArchive(fixture))
    try finishScan(store)
    let saved = try savedLayout(store)
    guard let change else { throw TestFailure(description: "scan boundary was not reached") }
    try change.get()
    try expect(!result.success && saved == fixture.originalLayout, "stale match replaced saved rows")
}

func testNativeImportLegacySource(_ root: URL) throws {
    let fixture = try Fixture(root: root, name: "native-legacy-source")
    defer { fixture.restorePermissions() }
    _ = try fixture.seedLayout()
    fixture.discoveryDefaults.removeObject(forKey: ApplicationDiscoveryIndex.defaultsKey)
    try fixture.fileManager.setAttributes([.posixPermissions: 0o111], ofItemAtPath: fixture.restricted.path)
    let store = fixture.store(restarting: true)
    store.performInitialScanIfNeeded()
    try finishScan(store)
    let path = fixture.originalLayout[2].app!
    let index = ApplicationDiscoveryIndex.load(from: fixture.discoveryDefaults)
    try expect(index.originsByTarget[path] == nil && index.unresolvedLegacySources[path] != nil &&
               store.apps.contains { $0.url.path == path }, "control did not retain the readable legacy app")
    let outside = fixture.directory.appendingPathComponent("Installer/Outside.app")
    try fixture.createApp(outside)
    let candidates = NativeLaunchpadAppIndex(sourcePaths: [fixture.source.path], customSourcePaths: [],
                                            savedPathOrder: [outside.path], previousIndex: ApplicationDiscoveryIndex())
    try expect(candidates.url(bundleID: "test.reconciliation.Outside", title: "Outside") == nil,
               "an unrelated partial scan admitted an app outside configured sources")
    let result = try runArchiveImport(store, folderArchive(fixture, app: "SavedTop"))
    try finishScan(store)
    let folder = try savedLayout(store).first { $0.folderName == "Imported" }
    try expect(result.success && folder?.folderApps == [path], "readable legacy app lost its imported folder")
}

func testNativeImportDuplicatePaths(_ root: URL) throws {
    let fixture = try Fixture(root: root, name: "native-duplicates")
    let store = try fixture.seedLayout()
    let db = fixture.directory.appendingPathComponent("duplicates.db")
    try writeNativeDatabase(db, """
        INSERT INTO groups VALUES (7,'Imported');
        INSERT INTO items(rowid,type,parent_id,ordering) VALUES
          (2,3,1,0),(3,4,2,0),(4,3,1,1),(5,4,4,0),(7,2,4,1),(8,3,7,0),(9,4,8,0),(10,4,8,1),(11,4,4,2);
        INSERT INTO apps VALUES (3,'SavedTop','test.reconciliation.SavedTop',NULL),
          (5,'SavedTop',NULL,NULL),(9,'Visible','test.reconciliation.Visible',NULL),(10,'Visible',NULL,NULL),
          (11,'Visible','test.reconciliation.Visible',NULL);
        """)
    // Inspect the import itself before the loader has a chance to repair duplicates.
    let index = NativeLaunchpadAppIndex(sourcePaths: [fixture.source.path], customSourcePaths: [],
                                       savedPathOrder: [], previousIndex: ApplicationDiscoveryIndex())
    let importer = NativeLaunchpadImporter(modelContext: store.modelContext!, applications: index)
    let result = try importer.importFromDatabasePath(db.path)
    let saved = try savedLayout(store)
    try expect(result.failedApps == ["SavedTop", "Visible", "Visible"] &&
               saved.map(\.kind) == ["app", "empty", "folder", "empty"],
               "duplicate records were not reported or changed the slot order")
    let restarted = fixture.store(restarting: true)
    restarted.performInitialScanIfNeeded()
    try finishScan(restarted)
    let reloaded = try savedLayout(restarted)
    for rows in [saved, reloaded] {
        let paths = rows.flatMap(\.folderApps) + rows.compactMap(\.app)
        try expect(paths.count == Set(paths).count &&
                   rows.first?.app == fixture.originalLayout[2].app &&
                   rows.first { $0.folderName == "Imported" }?.folderApps == [fixture.originalLayout[0].app!],
                   "duplicate import did not preserve the first occurrence of each app")
    }
}

func testPersistedNativeDuplicates(_ root: URL) throws {
    let fixture = try Fixture(root: root, name: "native-duplicate-recovery")
    let store = try fixture.seedLayout()
    let context = store.modelContext!
    let path = fixture.originalLayout[2].app!
    context.insert(PageEntryData(slotId: "page-0-pos-3", pageIndex: 0, position: 3, kind: "app", appPath: path))
    let folder = try context.fetch(FetchDescriptor<PageEntryData>()).first { $0.kind == "folder" }!
    folder.appPaths.append(contentsOf: folder.appPaths)
    try context.save()
    let restarted = fixture.store(restarting: true)
    restarted.performInitialScanIfNeeded()
    try finishScan(restarted)
    let repaired = try savedLayout(restarted)
    try expect(repaired.filter { $0.app == path }.count == 1 &&
               repaired.flatMap(\.folderApps) == fixture.originalLayout[1].folderApps,
               "previously persisted duplicates survived the first scan")
}
