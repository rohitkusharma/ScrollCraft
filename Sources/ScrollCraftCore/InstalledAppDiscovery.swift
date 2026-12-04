// File: InstalledAppDiscovery.swift (Module: ScrollCraftCore)
// Scans standard macOS Application directories to populate the excluded-apps picker
// and resolve friendly display names from bundle identifiers.

import AppKit
import Foundation

/// Lightweight descriptor for an installed `.app` bundle on the user's system.
public struct InstalledApp: Identifiable, Hashable, Sendable {
    public var id: String { bundleID }
    public let name: String
    public let bundleID: String
    public let url: URL

    /// Creates an `InstalledApp` record with resolved display name, bundle identifier, and file URL.
    public init(name: String, bundleID: String, url: URL) {
        self.name = name
        self.bundleID = bundleID
        self.url = url
    }
}

/// Discovers installed macOS applications across system and user Applications folders.
public enum InstalledAppDiscovery {
    /// Returns the default directories scanned for `.app` bundles.
    public static func defaultSearchDirectories() -> [URL] {
        let homeApps = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
        return [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            homeApps,
            URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        ]
    }

    /// Scans `directories` (up to one subfolder deep, e.g. `Utilities`), deduplicates by bundle ID,
    /// filters out `excludingBundleID` (ScrollCraft itself), and returns apps sorted alphabetically.
    public static func discoverApps(
        in directories: [URL] = defaultSearchDirectories(),
        excludingBundleID: String? = Bundle.main.bundleIdentifier
    ) -> [InstalledApp] {
        let fm = FileManager.default
        var seenBundleIDs = Set<String>()
        var apps: [InstalledApp] = []

        // Collect apps from each directory root while preserving uniqueness across search roots.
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

        // Sort case-insensitively by user-visible app name, breaking ties by bundle identifier.
        return apps.sorted { lhs, rhs in
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.bundleID < rhs.bundleID
        }
    }

    /// Resolves a human-readable app name for `bundleID` using cached scan results or Launch Services.
    public static func displayName(forBundleID bundleID: String, installedApps: [InstalledApp]) -> String? {
        if let match = installedApps.first(where: { $0.bundleID == bundleID }) {
            return match.name
        }
        // Fallback to Launch Services lookup in case the app lives outside standard search directories.
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let bundle = Bundle(url: url) else {
            return nil
        }
        return appName(for: bundle, url: url)
    }

    /// Recursively collects `.app` bundles within `directory` up to `remainingDepth` folder levels.
    private static func collectApps(
        in directory: URL,
        remainingDepth: Int,
        fm: FileManager,
        excludingBundleID: String?,
        seenBundleIDs: inout Set<String>,
        into apps: inout [InstalledApp]
    ) {
        // Read top-level entries, skipping hidden dotfiles and ignoring unreadable directories.
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for url in entries {
            if url.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                // Skip bundles lacking an identifier, excluded self-ID, or already-discovered duplicates.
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
                // Descend one level into regular subdirectories (such as /Applications/Utilities).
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

    /// Extracts the localized or Info.plist app name, falling back to the `.app` filename.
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
