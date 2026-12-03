import CoreGraphics
import Foundation
import Testing
@testable import AutoScrollCore

@Suite("ScrollMath Tests")
struct ScrollMathTests {
    @Test("Deadzone returns zero velocity")
    func deadzoneZero() {
        let v = ScrollMath.computeVelocity(
            dx: 8,
            dy: 8,
            deadzone: 14,
            speedMultiplier: 1.0,
            exponent: 1.65,
            verticalOnly: false
        )
        #expect(v == .zero)
    }

    @Test("Speed increases progressively with distance")
    func progressiveSpeed() {
        let near = ScrollMath.computeVelocity(
            dx: 0,
            dy: 30,
            deadzone: 14,
            speedMultiplier: 1.0,
            exponent: 1.65,
            verticalOnly: false
        )
        let far = ScrollMath.computeVelocity(
            dx: 0,
            dy: 180,
            deadzone: 14,
            speedMultiplier: 1.0,
            exponent: 1.65,
            verticalOnly: false
        )
        #expect(near.vy > 0)
        #expect(far.vy > near.vy * 4)
        #expect(near.vx == 0)
        #expect(far.direction == .down)
    }

    @Test("Per-axis deadzone prevents accidental horizontal drift")
    func axisSnap() {
        let v = ScrollMath.computeVelocity(
            dx: 4,
            dy: -80,
            deadzone: 14,
            speedMultiplier: 1.0,
            exponent: 1.65,
            verticalOnly: false
        )
        #expect(v.vx == 0)
        #expect(v.vy < 0)
        #expect(v.direction == .up)
    }

    @Test("Vertical only mode suppresses horizontal velocity")
    func verticalOnlySuppressesHorizontal() {
        let v = ScrollMath.computeVelocity(
            dx: 200,
            dy: 50,
            deadzone: 14,
            speedMultiplier: 1.0,
            exponent: 1.65,
            verticalOnly: true
        )
        #expect(v.vx == 0)
        #expect(v.vy > 0)
        #expect(v.direction == .down)
    }

    @Test("Quartz to Cocoa conversion flips Y using primary screen height")
    func quartzToCocoa() {
        let pt = ScrollMath.quartzToCocoa(point: CGPoint(x: 250, y: 300), primaryScreenHeight: 1080)
        #expect(pt == CGPoint(x: 250, y: 780))
    }
}

@Suite("ScrollStateMachine Tests")
struct ScrollStateMachineTests {
    @Test("Quick middle click toggles sticky mode and left click cancels cleanly")
    func quickClickStickyAndCancel() {
        let sm = ScrollStateMachine()
        let cfg = EngineConfig()
        let anchor = CGPoint(x: 500, y: 500)

        let downAction = sm.handleMiddleDown(at: anchor, nowMs: 1000, config: cfg, isAppExcluded: false)
        #expect(downAction == .consume)

        let upAction = sm.handleMiddleUp(at: CGPoint(x: 502, y: 503), nowMs: 1090, config: cfg)
        #expect(upAction == .consume)
        #expect(sm.state == .stickyActive(anchor: anchor, current: CGPoint(x: 502, y: 503)))

        sm.handleMouseMove(at: CGPoint(x: 500, y: 650), config: cfg)
        #expect(sm.state == .stickyActive(anchor: anchor, current: CGPoint(x: 500, y: 650)))

        let cancelDown = sm.handleNonMiddleMouseDown(buttonNumber: 0)
        #expect(cancelDown == .consume)
        #expect(sm.state == .idle)

        let cancelUp = sm.handleNonMiddleMouseUp(buttonNumber: 0)
        #expect(cancelUp == .consume)

        // Subsequent normal left clicks pass through
        #expect(sm.handleNonMiddleMouseDown(buttonNumber: 0) == .passThrough)
        #expect(sm.handleNonMiddleMouseUp(buttonNumber: 0) == .passThrough)
    }

    @Test("Smart passthrough replays middle click on link or tab")
    func smartPassthroughReplays() {
        let sm = ScrollStateMachine()
        let cfg = EngineConfig(smartPassthrough: true)
        let anchor = CGPoint(x: 320, y: 240)

        _ = sm.handleMiddleDown(at: anchor, nowMs: 2000, config: cfg, isAppExcluded: false)
        sm.updatePendingPassthrough(true)

        let upAction = sm.handleMiddleUp(at: anchor, nowMs: 2070, config: cfg)
        #expect(upAction == .consumeAndReplayMiddleClick(at: anchor))
        #expect(sm.state == .idle)
    }

    @Test("Hold and drag past deadzone enters holdActive and stops on release")
    func holdAndDragStopsOnRelease() {
        let sm = ScrollStateMachine()
        let cfg = EngineConfig(triggerMode: .both, deadzoneRadius: 14)
        let anchor = CGPoint(x: 400, y: 400)

        _ = sm.handleMiddleDown(at: anchor, nowMs: 3000, config: cfg, isAppExcluded: false)
        sm.handleMouseMove(at: CGPoint(x: 400, y: 450), config: cfg)
        #expect(sm.state == .holdActive(anchor: anchor, current: CGPoint(x: 400, y: 450)))

        let upAction = sm.handleMiddleUp(at: CGPoint(x: 400, y: 450), nowMs: 3600, config: cfg)
        #expect(upAction == .consume)
        #expect(sm.state == .idle)
    }

    @Test("Hold timer activates holdActive and stops on release")
    func holdTimerActivatesAndStopsOnRelease() {
        let sm = ScrollStateMachine()
        let cfg = EngineConfig(triggerMode: .both, holdThresholdMs: 220)
        let anchor = CGPoint(x: 400, y: 400)

        _ = sm.handleMiddleDown(at: anchor, nowMs: 4000, config: cfg, isAppExcluded: false)
        let activated = sm.handleHoldTimerFired(currentPoint: anchor, config: cfg)
        #expect(activated == true)
        #expect(sm.state == .holdActive(anchor: anchor, current: anchor))

        let upAction = sm.handleMiddleUp(at: anchor, nowMs: 4300, config: cfg)
        #expect(upAction == .consume)
        #expect(sm.state == .idle)
    }

    @Test("Excluded app passes through immediately")
    func excludedAppPassesThrough() {
        let sm = ScrollStateMachine()
        let cfg = EngineConfig()
        let action = sm.handleMiddleDown(at: .zero, nowMs: 5000, config: cfg, isAppExcluded: true)
        #expect(action == .passThrough)
        #expect(sm.state == .idle)
    }

    @Test("Escape key cancels sticky scrolling")
    func escapeCancels() {
        let sm = ScrollStateMachine()
        let cfg = EngineConfig()
        let anchor = CGPoint(x: 100, y: 100)

        _ = sm.handleMiddleDown(at: anchor, nowMs: 6000, config: cfg, isAppExcluded: false)
        _ = sm.handleMiddleUp(at: anchor, nowMs: 6050, config: cfg)
        #expect(sm.state.isScrollingActive == true)

        #expect(sm.handleEscapeKeyDown() == .consume)
        #expect(sm.state == .idle)
        #expect(sm.handleEscapeKeyDown() == .passThrough)
    }
}

@Suite("Reticle Size & Settings Tests")
struct ReticleSizeTests {
    @Test("ReticleMetrics scales proportionally and clamps out-of-range sizes")
    func reticleMetricsScaling() {
        let defaultMetrics = ReticleMetrics.forDiameter(30.0)
        #expect(defaultMetrics.diameter == 30.0)
        #expect(defaultMetrics.radius == 15.0)
        #expect(defaultMetrics.scale == 1.0)
        #expect(defaultMetrics.panelSize == 40.0)

        let largeMetrics = ReticleMetrics.forDiameter(60.0)
        #expect(largeMetrics.diameter == 60.0)
        #expect(largeMetrics.radius == 30.0)
        #expect(largeMetrics.scale == 2.0)
        #expect(largeMetrics.panelSize == 80.0)

        #expect(ReticleMetrics.forDiameter(4.0).diameter == 16.0)
        #expect(ReticleMetrics.forDiameter(200.0).diameter == 80.0)
    }

    @MainActor
    @Test("AutoScrollSettings persists and resets reticleSize")
    func settingsReticleSizePersistence() {
        let suiteName = "com.autoscroll.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AutoScrollSettings(defaults: defaults)
        #expect(settings.reticleSize == 30.0)
        #expect(settings.engineConfig.reticleSize == 30.0)

        settings.reticleSize = 46.0
        #expect(settings.engineConfig.reticleSize == 46.0)

        let reloaded = AutoScrollSettings(defaults: defaults)
        #expect(reloaded.reticleSize == 46.0)

        reloaded.resetDefaults()
        #expect(reloaded.reticleSize == 30.0)
        #expect(reloaded.engineConfig.reticleSize == 30.0)
    }

    @Test("InstalledAppDiscovery finds and sorts app bundles while filtering excluded ID")
    func installedAppDiscovery() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("AutoScrollAppDiscoveryTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        func makeFakeApp(relativePath: String, name: String, bundleID: String) throws {
            let appURL = tempDir.appendingPathComponent(relativePath, isDirectory: true)
            let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
            try fm.createDirectory(at: contentsURL, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleIdentifier": bundleID,
                "CFBundleDisplayName": name,
                "CFBundleName": name,
                "CFBundlePackageType": "APPL"
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contentsURL.appendingPathComponent("Info.plist"))
        }

        try makeFakeApp(relativePath: "Zeta.app", name: "Zeta", bundleID: "com.example.zeta")
        try makeFakeApp(relativePath: "Utilities/Alpha.app", name: "Alpha", bundleID: "com.example.alpha")
        try makeFakeApp(relativePath: "Self.app", name: "AutoScroll", bundleID: "com.autoscroll.mac")

        let apps = InstalledAppDiscovery.discoverApps(
            in: [tempDir],
            excludingBundleID: "com.autoscroll.mac"
        )
        #expect(apps.map(\.name) == ["Alpha", "Zeta"])
        #expect(apps.map(\.bundleID) == ["com.example.alpha", "com.example.zeta"])
        #expect(InstalledAppDiscovery.displayName(forBundleID: "com.example.zeta", installedApps: apps) == "Zeta")
    }
}
