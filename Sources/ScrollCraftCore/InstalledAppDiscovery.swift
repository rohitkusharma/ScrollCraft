import AppKit
import Foundation

public struct InstalledApp: Identifiable, Hashable, Sendable {
    public var id: String { bundleID }
    public let name: String
    public let bundleID: String
    public let url: URL

    public init(name: String, bundleID: String, url: URL) {
        self.name = name
        self.bundleID = bundleID
        self.url = url
    }
}

public enum InstalledAppDiscovery {
    public static func defaultSearchDirectories() -> [URL] {
        let homeApps = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
        return [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            homeApps,
            URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        ]
    }

    public static func discoverApps(
        in directories: [URL] = defaultSearchDirectories(),
        excludingBundleID: String? = Bundle.main.bundleIdentifier
    ) -> [InstalledApp] {
        let fm = FileManager.default
        var seenBundleIDs = Set<String>()
        var apps: [InstalledApp] = []

        for dir in directories {
            collectApps(
                in: dir,
                remainingDepth: 1,
                fm: fm,
                excludingBundleID: excludingBundleID,
                seenBundleIDs: &seenBundleIDs,
                into: &apps
            )
        }

        return apps.sorted { lhs, rhs in
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.bundleID < rhs.bundleID
        }
    }

    public static func displayName(forBundleID bundleID: String, installedApps: [InstalledApp]) -> String? {
        if let match = installedApps.first(where: { $0.bundleID == bundleID }) {
            return match.name
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let bundle = Bundle(url: url) else {
            return nil
        }
        return appName(for: bundle, url: url)
    }

    private static func collectApps(
        in directory: URL,
        remainingDepth: Int,
        fm: FileManager,
        excludingBundleID: String?,
        seenBundleIDs: inout Set<String>,
        into apps: inout [InstalledApp]
    ) {
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for url in entries {
            if url.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                guard let bundle = Bundle(url: url),
                      let bundleID = bundle.bundleIdentifier,
                      !bundleID.isEmpty,
                      bundleID != excludingBundleID,
                      seenBundleIDs.insert(bundleID).inserted else {
                    continue
                }
                let name = appName(for: bundle, url: url)
                apps.append(InstalledApp(name: name, bundleID: bundleID, url: url))
            } else if remainingDepth > 0 {
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    collectApps(
                        in: url,
                        remainingDepth: remainingDepth - 1,
                        fm: fm,
                        excludingBundleID: excludingBundleID,
                        seenBundleIDs: &seenBundleIDs,
                        into: &apps
                    )
                }
            }
        }
    }

    private static func appName(for bundle: Bundle, url: URL) -> String {
        if let display = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
           !display.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return display
        }
        if let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return url.deletingPathExtension().lastPathComponent
    }
}
