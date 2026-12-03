import AppKit
import AutoScrollCore
import Combine
import Foundation

@MainActor
public final class AppCoordinator: ObservableObject {
    public let settings: AutoScrollSettings
    private let reticleController: ReticleWindowController
    private let engine: ScrollEngine

    @Published public private(set) var isAccessibilityGranted: Bool
    @Published public private(set) var isTapRunning: Bool = false
    @Published public private(set) var isScrollingActive: Bool = false
    @Published public private(set) var lastExternalAppName: String?
    @Published public private(set) var lastExternalBundleID: String?
    @Published public var newBundleIDInput: String = ""
    @Published public var showExclusionsSection: Bool = false

    private var permissionPollTask: Task<Void, Never>?
    private var workspaceTask: Task<Void, Never>?

    public init() {
        let settings = AutoScrollSettings()
        let reticle = ReticleWindowController(reticleSize: settings.reticleSize)
        self.settings = settings
        self.reticleController = reticle
        self.isAccessibilityGranted = AccessibilityInspector.isTrusted(promptIfNeeded: false)

        weak var weakSelf: AppCoordinator?
        let callbacks = EngineCallbacks(
            onActivated: { anchor, verticalOnly in
                weakSelf?.isScrollingActive = true
                reticle.show(atQuartzPoint: anchor, verticalOnly: verticalOnly)
            },
            onDirectionChanged: { direction, verticalOnly in
                reticle.updateDirection(direction, verticalOnly: verticalOnly)
            },
            onDeactivated: {
                weakSelf?.isScrollingActive = false
                reticle.hide()
            },
            onTapStatusChanged: { running in
                weakSelf?.isTapRunning = running
            }
        )

        self.engine = ScrollEngine(config: settings.engineConfig, callbacks: callbacks)
        weakSelf = self

        settings.onConfigChanged = { [weak self] newConfig in
            self?.reticleController.updateSize(newConfig.reticleSize)
            self?.engine.updateConfig(newConfig)
        }

        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastExternalAppName = frontApp.localizedName
            lastExternalBundleID = frontApp.bundleIdentifier
            engine.updateFrontmostBundleID(frontApp.bundleIdentifier)
        }

        workspaceTask = Task { [weak self] in
            let notifications = NSWorkspace.shared.notificationCenter.notifications(
                named: NSWorkspace.didActivateApplicationNotification
            )
            for await notification in notifications {
                guard let self else { return }
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                    continue
                }
                let bundleID = app.bundleIdentifier
                let name = app.localizedName
                self.engine.updateFrontmostBundleID(bundleID)
                if bundleID != Bundle.main.bundleIdentifier {
                    self.lastExternalBundleID = bundleID
                    self.lastExternalAppName = name
                }
            }
        }

        startIfPermittedOrPoll()
    }

    deinit {
        permissionPollTask?.cancel()
        workspaceTask?.cancel()
    }

    public func requestAccessibilityPermission() {
        let trusted = AccessibilityInspector.isTrusted(promptIfNeeded: true)
        isAccessibilityGranted = trusted
        if trusted {
            _ = engine.start()
        } else {
            AccessibilityInspector.openAccessibilitySettings()
            startPermissionPolling()
        }
    }

    public func toggleLastExternalAppExclusion() {
        guard let bundleID = lastExternalBundleID else { return }
        if let idx = settings.excludedBundleIDs.firstIndex(of: bundleID) {
            settings.excludedBundleIDs.remove(at: idx)
        } else {
            settings.excludedBundleIDs.append(bundleID)
        }
    }

    public func removeExcludedBundleID(_ bundleID: String) {
        settings.excludedBundleIDs.removeAll { $0 == bundleID }
    }

    private func startIfPermittedOrPoll() {
        isAccessibilityGranted = AccessibilityInspector.isTrusted(promptIfNeeded: false)
        if isAccessibilityGranted {
            _ = engine.start()
        } else {
            startPermissionPolling()
        }
    }

    private func startPermissionPolling() {
        permissionPollTask?.cancel()
        permissionPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                let trusted = AccessibilityInspector.isTrusted(promptIfNeeded: false)
                self.isAccessibilityGranted = trusted
                if trusted, self.engine.start() {
                    return
                }
            }
        }
    }
}
