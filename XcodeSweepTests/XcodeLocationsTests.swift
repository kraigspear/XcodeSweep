import Foundation
import Testing
@testable import XcodeSweep

@Suite("Xcode locations")
struct XcodeLocationsTests {
    private let xcodeRoot = URL(filePath: "/Users/test/Library/Developer/Xcode", directoryHint: .isDirectory)

    @Test("Without custom locations, DerivedData and Archives sit in the Xcode folder")
    func defaultsSitInXcodeFolder() {
        let locations = XcodeLocations(xcodeRootURL: xcodeRoot, settings: [:])

        #expect(locations.derivedDataURL.path == "/Users/test/Library/Developer/Xcode/DerivedData")
        #expect(locations.archivesURL.path == "/Users/test/Library/Developer/Xcode/Archives")
    }

    /// To replicate: Xcode Settings → Locations → set DerivedData and Archives to Custom → scan.
    @Test("Absolute custom locations from Xcode's settings are used")
    func absoluteCustomLocationsAreUsed() {
        let settings = [
            "IDECustomDerivedDataLocation": "/Volumes/Fast/DerivedData",
            "IDECustomDistributionArchivesLocation": "~/Archives",
        ]

        let locations = XcodeLocations(xcodeRootURL: xcodeRoot, settings: settings)

        #expect(locations.derivedDataURL.path == "/Volumes/Fast/DerivedData")
        #expect(locations.archivesURL.path == NSString("~/Archives").expandingTildeInPath)
    }

    /// A workspace-relative location puts DerivedData beside each workspace, so there is no one folder to scan.
    @Test("A relative or empty custom location falls back to the Xcode folder")
    func relativeCustomLocationFallsBack() {
        let settings = ["IDECustomDerivedDataLocation": "DerivedData", "IDECustomDistributionArchivesLocation": ""]

        let locations = XcodeLocations(xcodeRootURL: xcodeRoot, settings: settings)

        #expect(locations.derivedDataURL.path == "/Users/test/Library/Developer/Xcode/DerivedData")
        #expect(locations.archivesURL.path == "/Users/test/Library/Developer/Xcode/Archives")
    }

    @Test("A scan reads DerivedData and Archives from their custom locations")
    func scanUsesCustomLocations() async throws {
        let fixture = try TempXcodeFixture()
        defer { fixture.cleanup() }
        let now = testISO8601Date("2026-11-21T10:00:00Z")
        let movedFixture = try TempXcodeFixture()
        defer { movedFixture.cleanup() }
        // Build the custom folders with the fixture helpers, then point the locations at them.
        _ = try movedFixture.addDerivedData(folderName: "Moved-abcdefghijklmnopqrstuvwxyzab", workspacePath: nil, lastAccessed: now)
        try movedFixture.addArchive(
            dateFolder: "2026-08-01", archiveName: "Moved 8-1-26", appName: "MovedApp",
            shortVersion: "1.0", buildVersion: "1", bundleID: "com.example.moved", creationDate: now
        )
        _ = try fixture.addDerivedData(folderName: "Default-abcdefghijklmnopqrstuvwxyzab", workspacePath: nil, lastAccessed: now)
        let storage = XcodeStorage(
            xcodeLocations: XcodeLocations(
                xcodeRootURL: fixture.xcodeRootURL,
                derivedDataURL: movedFixture.xcodeRootURL.appendingPathComponent("DerivedData", isDirectory: true),
                archivesURL: movedFixture.xcodeRootURL.appendingPathComponent("Archives", isDirectory: true)
            ),
            commandRunner: StubCommandRunner(),
            fileTrasher: RecordingFileTrasher(),
            now: { now }
        )

        let snapshot = try await finalScanSnapshot(from: storage)

        #expect(snapshot.itemsByCategory[.derivedData]?.map(\.name) == ["Moved"])
        #expect(snapshot.itemsByCategory[.archivesAndCaches]?.map(\.name) == ["MovedApp"])
    }


    /// A custom DerivedData folder may also hold a repository or other folders; only Xcode's own
    /// artifacts there may be offered for cleanup.
    @Test("In a custom DerivedData folder, only Xcode's artifacts can be deleted")
    func customDerivedDataProtectsUnrecognizedFolders() async throws {
        let fixture = try TempXcodeFixture()
        defer { fixture.cleanup() }
        let now = testISO8601Date("2026-11-21T10:00:00Z")
        let custom = fixture.rootURL.appendingPathComponent("CustomDerivedData", isDirectory: true)
        let project = custom.appendingPathComponent("App-abcdefghijklmnopqrstuvwxyzab", isDirectory: true)
        let recorded = custom.appendingPathComponent("Recorded", isDirectory: true)
        let moduleCache = custom.appendingPathComponent("ModuleCache.noindex", isDirectory: true)
        let repository = custom.appendingPathComponent("MyRepo", isDirectory: true)
        let unrelated = custom.appendingPathComponent("Notes", isDirectory: true)
        for folder in [project, recorded, moduleCache, repository, unrelated] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 64).write(to: folder.appendingPathComponent("file.bin"))
        }
        let xcodePlist: [String: Any] = ["WorkspacePath": "/nonexistent/Recorded.xcodeproj", "LastAccessedDate": now]
        try PropertyListSerialization.data(fromPropertyList: xcodePlist, format: .xml, options: 0)
            .write(to: recorded.appendingPathComponent("info.plist"))
        // A plist at the very path Xcode uses, so only its contents can disqualify it on any volume.
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.repo"], format: .xml, options: 0)
            .write(to: repository.appendingPathComponent("info.plist"))
        let storage = XcodeStorage(
            xcodeLocations: XcodeLocations(xcodeRootURL: fixture.xcodeRootURL, derivedDataURL: custom),
            commandRunner: StubCommandRunner(),
            fileTrasher: RecordingFileTrasher(),
            now: { now }
        )

        let snapshot = try await finalScanSnapshot(from: storage)
        let everything = snapshot.itemsByCategory.values.flatMap(\.self)
        let plan = DeletionPlan(selection: everything)

        let deletablePaths = Set(plan.deletableItems.compactMap(\.path).map(\.standardizedFileURL.path))
        #expect(deletablePaths == Set([project, recorded, moduleCache].map(\.standardizedFileURL.path)))
        // Listed, protected, and unmeasured, so they can't inflate Xcode's totals.
        for folder in [repository, unrelated] {
            let item = try #require(everything.first { $0.path?.standardizedFileURL == folder.standardizedFileURL })
            #expect(!item.isDeletable)
            #expect(item.sizeBytes == 0)
            #expect(item.statusExplanation == "Not recognized as Xcode's, so it's left alone and not counted.")
        }
        let xcodeBytes = everything.filter(\.isDeletable).reduce(0) { $0 + $1.sizeBytes }
        #expect(StorageInventory(snapshot: snapshot).totalBytes == xcodeBytes)
    }

    @Test("Default additional DerivedData locations include Periphery Pro and Periphery caches")
    func defaultAdditionalDerivedDataLocationsIncludePeriphery() {
        let cachesURL = URL(filePath: "/Users/test/Library/Caches", directoryHint: .isDirectory)

        let locations = XcodeLocations.defaultAdditionalDerivedDataLocations(in: cachesURL)

        #expect(locations == [
            AdditionalDerivedDataLocation(
                source: "Periphery Pro",
                url: cachesURL.appendingPathComponent("periphery.pro", isDirectory: true)
            ),
            AdditionalDerivedDataLocation(
                source: "Periphery",
                url: cachesURL.appendingPathComponent("com.github.peripheryapp", isDirectory: true)
            ),
        ])
    }

    @Test("Scans additional DerivedData locations, tags their source, deduplicates roots, and ignores unrelated entries")
    func scansAdditionalDerivedDataLocations() async throws {
        let fixture = try TempXcodeFixture()
        defer { fixture.cleanup() }
        let now = testISO8601Date("2026-11-21T10:00:00Z")
        let tenDaysAgo = now.addingTimeInterval(-10 * 86400)
        let activeWorkspace = try fixture.createWorkspace(folderName: "active-repo", projectName: "Klimate.xcodeproj")

        // Populate primary DerivedData so duplicating its root would visibly double-count if deduplication failed.
        let primaryFolder = try fixture.addDerivedData(
            folderName: "PrimaryApp-abcdefghijklmnopqrstuvwxyzab",
            workspacePath: activeWorkspace.path,
            lastAccessed: tenDaysAgo
        )

        let peripheryProDir = fixture.rootURL.appendingPathComponent("Caches/periphery.pro", isDirectory: true)
        let orphanedFolder = peripheryProDir.appendingPathComponent("DerivedData-9a9d8bd8-orphan", isDirectory: true)
        let activeFolder = peripheryProDir.appendingPathComponent("DerivedData-9a9d8bd8-active", isDirectory: true)
        let noPlistFolder = peripheryProDir.appendingPathComponent("DerivedData-9a9d8bd8-noplist", isDirectory: true)
        let hashNoPlistFolder = peripheryProDir.appendingPathComponent("LegacyApp-abcdefghijklmnopqrstuvwxyzab", isDirectory: true)
        let plistOnlyFolder = peripheryProDir.appendingPathComponent("CustomNamedCache", isDirectory: true)
        let unrelatedFolder = peripheryProDir.appendingPathComponent("UnrelatedCache", isDirectory: true)
        for folder in [orphanedFolder, activeFolder, noPlistFolder, hashNoPlistFolder, plistOnlyFolder, unrelatedFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 128).write(to: folder.appendingPathComponent("build.bin"))
        }
        try Data(repeating: 2, count: 32).write(to: peripheryProDir.appendingPathComponent("validation.cache"))

        try PropertyListSerialization.data(
            fromPropertyList: ["WorkspacePath": "/nonexistent/Klimate.xcodeproj", "LastAccessedDate": tenDaysAgo],
            format: .xml,
            options: 0
        ).write(to: orphanedFolder.appendingPathComponent("info.plist"))
        try PropertyListSerialization.data(
            fromPropertyList: ["WorkspacePath": activeWorkspace.path, "LastAccessedDate": tenDaysAgo],
            format: .xml,
            options: 0
        ).write(to: activeFolder.appendingPathComponent("info.plist"))
        try PropertyListSerialization.data(
            fromPropertyList: ["WorkspacePath": activeWorkspace.path, "LastAccessedDate": tenDaysAgo],
            format: .xml,
            options: 0
        ).write(to: plistOnlyFolder.appendingPathComponent("info.plist"))

        let missingPeripheryDir = fixture.rootURL.appendingPathComponent("Caches/com.github.peripheryapp", isDirectory: true)
        let storage = XcodeStorage(
            xcodeLocations: XcodeLocations(
                xcodeRootURL: fixture.xcodeRootURL,
                additionalDerivedDataLocations: [
                    AdditionalDerivedDataLocation(source: "Periphery Pro", url: peripheryProDir),
                    AdditionalDerivedDataLocation(source: "Periphery Pro Duplicate", url: peripheryProDir),
                    AdditionalDerivedDataLocation(source: "Periphery", url: missingPeripheryDir),
                    AdditionalDerivedDataLocation(
                        source: "Duplicate Primary",
                        url: fixture.xcodeRootURL.appendingPathComponent("DerivedData", isDirectory: true)
                    ),
                ]
            ),
            commandRunner: StubCommandRunner(),
            fileTrasher: RecordingFileTrasher(),
            now: { now }
        )

        let snapshot = try await finalScanSnapshot(from: storage)

        #expect(snapshot.failures.isEmpty)
        let derived = try #require(snapshot.itemsByCategory[.derivedData])
        #expect(derived.count == 6)
        #expect(snapshot.itemsByCategory[.archivesAndCaches]?.isEmpty == true)

        let primaryMatches = derived.filter { $0.path?.standardizedFileURL == primaryFolder.standardizedFileURL }
        #expect(primaryMatches.count == 1)
        #expect(primaryMatches.first?.metadata.contains(where: { $0.key == "Source" }) == false)

        let orphanedMatches = derived.filter { $0.path?.standardizedFileURL == orphanedFolder.standardizedFileURL }
        #expect(orphanedMatches.count == 1)
        let orphanedItem = try #require(orphanedMatches.first)
        #expect(orphanedItem.name == "Klimate")
        #expect(orphanedItem.status == .orphaned)
        #expect(orphanedItem.isReclaimable)
        #expect(orphanedItem.deletionMethod == .trashFile(orphanedFolder))
        #expect(orphanedItem.subtitle.hasPrefix("Periphery Pro • Missing: "))
        #expect(orphanedItem.metadata.first == MetadataEntry(key: "Source", value: "Periphery Pro"))

        let activeItem = try #require(derived.first { $0.path?.standardizedFileURL == activeFolder.standardizedFileURL })
        #expect(activeItem.name == "Klimate")
        #expect(activeItem.status == .active)
        #expect(activeItem.subtitle.hasPrefix("Periphery Pro • "))

        let noPlistItem = try #require(derived.first { $0.path?.standardizedFileURL == noPlistFolder.standardizedFileURL })
        #expect(noPlistItem.name == "DerivedData-9a9d8bd8-noplist")
        #expect(noPlistItem.status == .orphaned)
        #expect(noPlistItem.subtitle.hasPrefix("Periphery Pro • Missing info.plist"))

        let hashNoPlistItem = try #require(derived.first { $0.path?.standardizedFileURL == hashNoPlistFolder.standardizedFileURL })
        #expect(hashNoPlistItem.status == .orphaned)
        #expect(hashNoPlistItem.subtitle.hasPrefix("Periphery Pro • Missing info.plist"))

        let plistOnlyItem = try #require(derived.first { $0.path?.standardizedFileURL == plistOnlyFolder.standardizedFileURL })
        #expect(plistOnlyItem.name == "Klimate")
        #expect(plistOnlyItem.status == .active)
        #expect(plistOnlyItem.deletionMethod == .trashFile(plistOnlyFolder))
    }

    @Test("Custom DerivedData pointing at a Periphery cache preserves tool recognition, attribution, and custom-root protection")
    func customDerivedDataOverlappingPeripheryCache() async throws {
        let fixture = try TempXcodeFixture()
        defer { fixture.cleanup() }
        let now = testISO8601Date("2026-11-21T10:00:00Z")
        let peripheryProDir = fixture.rootURL.appendingPathComponent("Caches/periphery.pro", isDirectory: true)
        let toolPlistFolder = peripheryProDir.appendingPathComponent("DerivedData-9a9d8bd8-plist", isDirectory: true)
        let toolNoPlistFolder = peripheryProDir.appendingPathComponent("DerivedData-9a9d8bd8-noplist", isDirectory: true)
        let unrelatedFolder = peripheryProDir.appendingPathComponent("Notes", isDirectory: true)
        for folder in [toolPlistFolder, toolNoPlistFolder, unrelatedFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 64).write(to: folder.appendingPathComponent("file.bin"))
        }
        try PropertyListSerialization.data(
            fromPropertyList: ["WorkspacePath": "/nonexistent/App.xcodeproj", "LastAccessedDate": now],
            format: .xml,
            options: 0
        ).write(to: toolPlistFolder.appendingPathComponent("info.plist"))

        let storage = XcodeStorage(
            xcodeLocations: XcodeLocations(
                xcodeRootURL: fixture.xcodeRootURL,
                derivedDataURL: peripheryProDir,
                additionalDerivedDataLocations: [
                    AdditionalDerivedDataLocation(source: "Periphery Pro", url: peripheryProDir),
                ]
            ),
            commandRunner: StubCommandRunner(),
            fileTrasher: RecordingFileTrasher(),
            now: { now }
        )

        let snapshot = try await finalScanSnapshot(from: storage)
        let derived = try #require(snapshot.itemsByCategory[.derivedData])
        #expect(derived.count == 2)

        let plistItem = try #require(derived.first { $0.path?.standardizedFileURL == toolPlistFolder.standardizedFileURL })
        #expect(plistItem.metadata.first == MetadataEntry(key: "Source", value: "Periphery Pro"))
        #expect(plistItem.deletionMethod == .trashFile(toolPlistFolder))

        let noPlistItem = try #require(derived.first { $0.path?.standardizedFileURL == toolNoPlistFolder.standardizedFileURL })
        #expect(noPlistItem.status == .orphaned)
        #expect(noPlistItem.metadata.first == MetadataEntry(key: "Source", value: "Periphery Pro"))
        #expect(noPlistItem.deletionMethod == .trashFile(toolNoPlistFolder))

        let archivesAndCaches = try #require(snapshot.itemsByCategory[.archivesAndCaches])
        let protectedUnrelated = try #require(archivesAndCaches.first { $0.path?.standardizedFileURL == unrelatedFolder.standardizedFileURL })
        #expect(!protectedUnrelated.isDeletable)
        #expect(protectedUnrelated.sizeBytes == 0)
    }
}
