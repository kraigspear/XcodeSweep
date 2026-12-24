import Foundation

/// An extra folder where a build tool (such as Periphery) stores Xcode-format DerivedData directories.
struct AdditionalDerivedDataLocation: Equatable, Sendable {
    let source: String
    let url: URL
}

/// Where Xcode keeps the data XcodeSweep scans. DerivedData and archives default to the Xcode folder,
/// and Xcode's Locations settings can move each one elsewhere.
struct XcodeLocations: Equatable, Sendable {
    /// `~/Library/Developer/Xcode` for the real Xcode.
    let xcodeRootURL: URL
    let derivedDataURL: URL
    let archivesURL: URL
    /// Extra folders containing Xcode-format DerivedData directories created by companion tools.
    let additionalDerivedDataLocations: [AdditionalDerivedDataLocation]

    /// Locations under `xcodeRootURL`, unless given.
    init(
        xcodeRootURL: URL,
        derivedDataURL: URL? = nil,
        archivesURL: URL? = nil,
        additionalDerivedDataLocations: [AdditionalDerivedDataLocation] = []
    ) {
        self.xcodeRootURL = xcodeRootURL
        self.derivedDataURL = derivedDataURL ?? xcodeRootURL.appendingPathComponent("DerivedData", isDirectory: true)
        self.archivesURL = archivesURL ?? xcodeRootURL.appendingPathComponent("Archives", isDirectory: true)
        self.additionalDerivedDataLocations = additionalDerivedDataLocations
    }

    /// Locations under `xcodeRootURL`, moved where `settings`, Xcode's preferences, say.
    ///
    /// Only an absolute custom location is used. A relative one puts DerivedData beside each
    /// workspace, which leaves no single folder to scan.
    init(
        xcodeRootURL: URL,
        settings: [String: Any],
        additionalDerivedDataLocations: [AdditionalDerivedDataLocation] = []
    ) {
        self.init(
            xcodeRootURL: xcodeRootURL,
            derivedDataURL: Self.customLocation(settings["IDECustomDerivedDataLocation"] as? String),
            archivesURL: Self.customLocation(settings["IDECustomDistributionArchivesLocation"] as? String),
            additionalDerivedDataLocations: additionalDerivedDataLocations
        )
    }

    /// Whether DerivedData is somewhere other than its default in the Xcode folder; such a folder
    /// may hold things Xcode didn't create.
    var hasCustomDerivedData: Bool {
        derivedDataURL.standardizedFileURL.path
            != xcodeRootURL.appendingPathComponent("DerivedData", isDirectory: true).standardizedFileURL.path
    }

    /// The real Xcode folder, with the locations Xcode's settings choose.
    static func current() -> XcodeLocations {
        let homeURL = FileManager.default.homeDirectoryForCurrentUser
        let cachesURL = homeURL.appendingPathComponent("Library/Caches", isDirectory: true)
        return XcodeLocations(
            xcodeRootURL: homeURL.appendingPathComponent("Library/Developer/Xcode", isDirectory: true),
            settings: UserDefaults(suiteName: "com.apple.dt.Xcode")?.dictionaryRepresentation() ?? [:],
            additionalDerivedDataLocations: defaultAdditionalDerivedDataLocations(in: cachesURL)
        )
    }

    /// Companion-tool cache folders under `cachesURL` that store Xcode-format DerivedData directories.
    static func defaultAdditionalDerivedDataLocations(in cachesURL: URL) -> [AdditionalDerivedDataLocation] {
        [
            AdditionalDerivedDataLocation(
                source: "Periphery Pro",
                url: cachesURL.appendingPathComponent("periphery.pro", isDirectory: true)
            ),
            AdditionalDerivedDataLocation(
                source: "Periphery",
                url: cachesURL.appendingPathComponent("com.github.peripheryapp", isDirectory: true)
            ),
        ]
    }

    private static func customLocation(_ path: String?) -> URL? {
        guard let path else { return nil }
        let expanded = NSString(string: path).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }
}
