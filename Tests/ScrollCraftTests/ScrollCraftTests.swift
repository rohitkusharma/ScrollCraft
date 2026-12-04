// File: ScrollCraftTests.swift (Module: ScrollCraftTests)
// Swift Testing suites verifying ScrollMath, ScrollStateMachine, ReticleMetrics, Settings persistence,
// per-device direction & Chromium swipe flag math, InstalledAppDiscovery, and ThreeFingerTapDetector.

import CoreGraphics
import Foundation
import Testing
@testable import ScrollCraftCore

/// Verifies velocity curves, deadzone thresholds, axis snapping, and coordinate conversion.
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

/// Verifies auto-scroll state transitions for click-toggle, hold-drag, smart passthrough, exclusions, and Escape.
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

/// Verifies reticle geometry scaling, UserDefaults persistence, direction math, app discovery, and 3-finger tap detection.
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
    @Test("ScrollCraftSettings persists and resets reticleSize")
    func settingsReticleSizePersistence() {
        let suiteName = "com.scrollcraft.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = ScrollCraftSettings(defaults: defaults)
        #expect(settings.reticleSize == 30.0)
        #expect(settings.engineConfig.reticleSize == 30.0)

        settings.reticleSize = 46.0
        #expect(settings.engineConfig.reticleSize == 46.0)

        let reloaded = ScrollCraftSettings(defaults: defaults)
        #expect(reloaded.reticleSize == 46.0)

        reloaded.resetDefaults()
        #expect(reloaded.reticleSize == 30.0)
        #expect(reloaded.engineConfig.reticleSize == 30.0)
    }

    @Test("ScrollDirectionMath computes inversion correctly against macOS natural setting")
    func scrollDirectionMath() {
        #expect(ScrollDirectionMath.shouldFlip(mode: .system, systemNatural: true) == false)
        #expect(ScrollDirectionMath.shouldFlip(mode: .system, systemNatural: false) == false)

        #expect(ScrollDirectionMath.shouldFlip(mode: .natural, systemNatural: true) == false)
        #expect(ScrollDirectionMath.shouldFlip(mode: .natural, systemNatural: false) == true)

        #expect(ScrollDirectionMath.shouldFlip(mode: .classic, systemNatural: true) == true)
        #expect(ScrollDirectionMath.shouldFlip(mode: .classic, systemNatural: false) == false)

        let naturalTrackpad = DeviceScrollProfile.defaultTrackpadFallback()
        #expect(naturalTrackpad.verticalDirection == .natural)
        #expect(naturalTrackpad.horizontalDirection == .natural)
        #expect(ScrollDirectionMath.directionInvertedValue(for: naturalTrackpad) == 0)

        let systemTrackpad = DeviceScrollProfile(
            id: "builtin:trackpad",
            deviceName: "Built-in Trackpad",
            kind: .trackpad,
            verticalDirection: .system,
            horizontalDirection: .system
        )
        #expect(ScrollDirectionMath.directionInvertedValue(for: systemTrackpad) == 0)

        var invertedTrackpad = naturalTrackpad
        invertedTrackpad.invertBrowserSwipe = true
        #expect(ScrollDirectionMath.directionInvertedValue(for: invertedTrackpad) == 1)

        let mouseFallback = DeviceScrollProfile.defaultMouseFallback()
        #expect(mouseFallback.horizontalDirection == .system)
        #expect(ScrollDirectionMath.directionInvertedValue(for: mouseFallback) == nil)
    }

    @Test("ScrollDeltaValues transforms direction, speed, and preserves non-zero integer ticks")
    func scrollDeltaTransform() {
        let raw = ScrollDeltaValues(
            deltaY: 1,
            deltaX: -2,
            fixedY: 0.5,
            fixedX: -1.0,
            pointY: 10,
            pointX: -20,
            accelY: 10.0,
            accelX: -20.0,
            rawY: 10.0,
            rawX: -20.0
        )

        let flipped = raw.transformed(flipY: true, flipX: false, speed: 1.5)
        #expect(flipped.deltaY == -2)
        #expect(flipped.deltaX == -3)
        #expect(flipped.fixedY == -0.75)
        #expect(flipped.fixedX == -1.5)
        #expect(flipped.pointY == -15)
        #expect(flipped.pointX == -30)
        #expect(flipped.accelY == -15.0)
        #expect(flipped.rawY == -15.0)

        let gentle = raw.transformed(flipY: true, flipX: false, speed: 0.25)
        #expect(gentle.deltaY == -1)
    }

    @MainActor
    @Test("ScrollCraftSettings persists per-device scroll profiles and resets defaults")
    func deviceProfilePersistence() {
        let suiteName = "com.scrollcraft.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mouse = InputDeviceInfo(
            id: InputDeviceInfo.stableID(name: "Dell Wireless Device", kind: .mouse, vendorID: 1226, productID: 189, isBuiltIn: false),
            name: "Dell Wireless Device",
            kind: .mouse,
            transport: "USB",
            vendorID: 1226,
            productID: 189,
            isBuiltIn: false
        )
        let trackpadID = InputDeviceInfo.stableID(name: "Built-in Trackpad", kind: .trackpad, vendorID: -1, productID: -1, isBuiltIn: true)
        #expect(trackpadID == "builtin:trackpad")

        let settings = ScrollCraftSettings(defaults: defaults)
        var profile = settings.profile(for: mouse)
        #expect(profile.verticalDirection == .classic)
        profile.verticalDirection = .natural
        profile.speedMultiplier = 1.75
        profile.smoothScrolling = true
        settings.updateProfile(profile)

        let reloaded = ScrollCraftSettings(defaults: defaults)
        let saved = reloaded.profile(for: mouse)
        #expect(saved.verticalDirection == .natural)
        #expect(saved.speedMultiplier == 1.75)
        #expect(saved.smoothScrolling == true)

        reloaded.resetDefaults()
        #expect(reloaded.profile(for: mouse).verticalDirection == .classic)
        #expect(reloaded.profile(for: mouse).smoothScrolling == false)

        // Legacy profile JSON without invertBrowserSwipe key decodes cleanly as false,
        // and updated invertBrowserSwipe persists across reloads.
        let legacyJSON = """
        {"id":"builtin:trackpad","deviceName":"Built-in Trackpad","kind":"trackpad","verticalDirection":"natural","horizontalDirection":"natural","speedMultiplier":1,"smoothScrolling":true}
        """.data(using: .utf8)!
        let decodedLegacy = try! JSONDecoder().decode(DeviceScrollProfile.self, from: legacyJSON)
        #expect(decodedLegacy.invertBrowserSwipe == false)

        let trackpad = InputDeviceInfo(
            id: trackpadID,
            name: "Built-in Trackpad",
            kind: .trackpad,
            transport: "Internal",
            vendorID: -1,
            productID: -1,
            isBuiltIn: true
        )
        var tpProfile = reloaded.profile(for: trackpad)
        tpProfile.invertBrowserSwipe = true
        reloaded.updateProfile(tpProfile)
        let reloadedAgain = ScrollCraftSettings(defaults: defaults)
        #expect(reloadedAgain.profile(for: trackpad).invertBrowserSwipe == true)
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

    @Test("ThreeFingerTapDetector triggers on quick 3-finger tap and rejects swipes or 2-finger taps")
    func threeFingerTapDetection() {
        #expect(MemoryLayout<MTTouch>.stride == 96)

        var detector = ThreeFingerTapDetector()
        let down: [TouchSample] = [
            TouchSample(id: 1, state: 4, x: 0.30, y: 0.50),
            TouchSample(id: 2, state: 4, x: 0.50, y: 0.52),
            TouchSample(id: 3, state: 4, x: 0.70, y: 0.50)
        ]
        #expect(detector.processFrame(timestamp: 1.00, touches: down) == false)
        let hold: [TouchSample] = [
            TouchSample(id: 1, state: 5, x: 0.305, y: 0.505),
            TouchSample(id: 2, state: 5, x: 0.505, y: 0.522),
            TouchSample(id: 3, state: 5, x: 0.702, y: 0.502)
        ]
        #expect(detector.processFrame(timestamp: 1.08, touches: hold) == false)
        #expect(detector.processFrame(timestamp: 1.12, touches: []) == true)

        // 3-finger swipe should NOT trigger
        #expect(detector.processFrame(timestamp: 2.00, touches: down) == false)
        let moved: [TouchSample] = [
            TouchSample(id: 1, state: 5, x: 0.30, y: 0.65),
            TouchSample(id: 2, state: 5, x: 0.50, y: 0.67),
            TouchSample(id: 3, state: 5, x: 0.70, y: 0.65)
        ]
        #expect(detector.processFrame(timestamp: 2.09, touches: moved) == false)
        #expect(detector.processFrame(timestamp: 2.15, touches: []) == false)

        // 2-finger tap should NOT trigger
        let twoFingers = Array(down.prefix(2))
        #expect(detector.processFrame(timestamp: 3.00, touches: twoFingers) == false)
        #expect(detector.processFrame(timestamp: 3.08, touches: []) == false)
    }

    @Test("ScrollStateMachine external toggle starts and stops sticky scrolling")
    func externalToggleSticky() {
        let sm = ScrollStateMachine()
        let cfg = EngineConfig()
        let anchor = CGPoint(x: 420, y: 310)

        let started = sm.handleExternalToggle(at: anchor, config: cfg, isAppExcluded: false)
        #expect(started == true)
        #expect(sm.state == .stickyActive(anchor: anchor, current: anchor))

        let stopped = sm.handleExternalToggle(at: anchor, config: cfg, isAppExcluded: false)
        #expect(stopped == false)
        #expect(sm.state == .idle)
    }
}
