// File: MenuBarView.swift (Module: ScrollCraft)
// SwiftUI popover UI rendered inside the menu bar window: header toggle, permission banner,
// Scroll Devices per-device rules card, Auto-Scroll settings & exclusions, and footer controls.

import AppKit
import ScrollCraftCore
import SwiftUI

/// Primary menu bar popover view driving ScrollCraft configuration.
struct MenuBarView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var settings: ScrollCraftSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if !coordinator.isAccessibilityGranted || !coordinator.isTapRunning {
                accessibilityBanner
            }

            Divider()

            Picker("", selection: $coordinator.selectedTab) {
                ForEach(MenuBarTab.allCases, id: \.self) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            if coordinator.selectedTab == .devices {
                devicesTab
            } else {
                autoScrollTab
            }

            Divider()

            footerSection
        }
        .padding(14)
        .frame(width: 340)
        .onAppear {
            coordinator.refreshPermissionStates()
        }
    }

    /// Top header displaying the app icon badge, live status subtitle, and master enable switch.
    private var headerSection: some View {
        HStack(spacing: 10) {
            Image(nsImage: headerLogoImage)

            VStack(alignment: .leading, spacing: 2) {
                Text("ScrollCraft")
                    .font(.headline)
                Text(statusSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Toggle("", isOn: $settings.isEnabled)
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }

    /// Warning banner shown until macOS Accessibility permission and the event tap are active.
    private var accessibilityBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.circle.fill")
                    .foregroundStyle(.orange)
                Text("Accessibility Permission Needed")
                    .font(.subheadline.weight(.semibold))
            }
            Text("ScrollCraft needs Accessibility access to customize device scrolling and detect middle-mouse clicks.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Grant Permission & Open Settings") {
                coordinator.requestAccessibilityPermission()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(10)
        .background(Color.orange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// Tab 1: Per-device scroll rules (device picker, Vertical/Horizontal modes, swipe toggle, speed, smooth scrolling).
    private var devicesTab: some View {
        let profiles = coordinator.selectableDeviceProfiles()
        let activeProfile = coordinator.currentSelectedProfile()

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle("Per-device scroll rules", isOn: $settings.perDeviceScrollEnabled)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(settings.systemNaturalScrolling ? "macOS: Natural" : "macOS: Classic")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.14))
                    .clipShape(Capsule())
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Device")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Device", selection: $coordinator.selectedDeviceID) {
                    ForEach(profiles) { profile in
                        Label(profile.deviceName, systemImage: profile.kind.symbolName)
                            .tag(profile.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                if !profiles.contains(where: { $0.kind == .mouse && !$0.id.hasPrefix("fallback:") }) {
                    Text("Move or scroll an external mouse to detect it automatically.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: activeProfile.kind.symbolName)
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(activeProfile.deviceName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(coordinator.deviceSubtitle(for: activeProfile))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if activeProfile.id != "builtin:trackpad" && !activeProfile.id.hasPrefix("fallback:") {
                        Button("Hide") {
                            coordinator.hideDevice(id: activeProfile.id)
                        }
                        .controlSize(.mini)
                    }
                    Button("Reset") {
                        settings.resetProfile(
                            forID: activeProfile.id,
                            kind: activeProfile.kind,
                            name: activeProfile.deviceName
                        )
                    }
                    .controlSize(.mini)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Vertical Natural Scrolling")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Vertical Natural Scrolling", selection: profileBinding(for: activeProfile, keyPath: \.verticalDirection)) {
                        ForEach(ScrollDirectionMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Horizontal Natural Scrolling")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Horizontal Natural Scrolling", selection: profileBinding(for: activeProfile, keyPath: \.horizontalDirection)) {
                        ForEach(ScrollDirectionMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                if activeProfile.kind == .trackpad {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Reverse browser swipe direction", isOn: profileBinding(for: activeProfile, keyPath: \.invertBrowserSwipe))
                            .font(.subheadline)
                        Text(
                            activeProfile.invertBrowserSwipe
                                ? "2-finger drag left → Forward, right → Back (Chromium)."
                                : "2-finger drag left → Back, right → Forward (Chromium)."
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }

                sliderRow(
                    title: "Scroll Speed",
                    valueText: String(format: "%.2fx", activeProfile.speedMultiplier),
                    value: profileBinding(for: activeProfile, keyPath: \.speedMultiplier),
                    range: 0.25...4.0,
                    step: 0.05
                )

                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Smooth wheel scrolling", isOn: profileBinding(for: activeProfile, keyPath: \.smoothScrolling))
                        .font(.subheadline)
                    Text("Interpolates notched mouse wheel steps at 120 Hz.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(Color.secondary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .disabled(!settings.perDeviceScrollEnabled)
            .opacity(settings.perDeviceScrollEnabled ? 1.0 : 0.5)

            if !settings.ignoredDeviceIDs.isEmpty {
                Button("Show \(settings.ignoredDeviceIDs.count) hidden device(s)") {
                    coordinator.restoreHiddenDevices()
                }
                .font(.caption)
                .buttonStyle(.link)
            }
        }
    }

    /// Tab 2: Middle-click & 3-finger tap auto-scroll controls, reticle sizing, and app exclusions.
    private var autoScrollTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Middle-click auto-scroll", isOn: $settings.autoScrollEnabled)
                .font(.subheadline.weight(.medium))

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Trigger Mode")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Trigger Mode", selection: $settings.triggerMode) {
                        ForEach(TriggerMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Scroll Axes")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Scroll Axes", selection: $settings.scrollAxes) {
                        ForEach(ScrollAxes.allCases, id: \.self) { axes in
                            Text(axes.displayName).tag(axes)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                sliderRow(
                    title: "Auto-Scroll Speed",
                    valueText: String(format: "%.1fx", settings.speedMultiplier),
                    value: $settings.speedMultiplier,
                    range: 0.2...3.0,
                    step: 0.1
                )

                sliderRow(
                    title: "Deadzone Radius",
                    valueText: "\(Int(settings.deadzoneRadius)) px",
                    value: $settings.deadzoneRadius,
                    range: 4...40,
                    step: 1
                )

                sliderRow(
                    title: "Acceleration Curve",
                    valueText: String(format: "%.2f", settings.accelerationExponent),
                    value: $settings.accelerationExponent,
                    range: 1.1...2.2,
                    step: 0.05
                )

                sliderRow(
                    title: "Reticle Size",
                    valueText: "\(Int(settings.reticleSize)) px",
                    value: $settings.reticleSize,
                    range: 20...60,
                    step: 1
                )
                .disabled(!settings.showReticle)
                .opacity(settings.showReticle ? 1.0 : 0.5)

                VStack(alignment: .leading, spacing: 6) {
                    Toggle("3-finger tap on trackpad", isOn: $settings.threeFingerTapAutoScroll)
                        .font(.subheadline)
                    Toggle("Smart link & tab passthrough", isOn: $settings.smartPassthrough)
                        .font(.subheadline)
                    Toggle("Show floating origin reticle", isOn: $settings.showReticle)
                        .font(.subheadline)
                    Toggle("Reverse auto-scroll direction", isOn: $settings.reverseDirection)
                        .font(.subheadline)
                }

                Divider()

                exclusionsSection
            }
            .disabled(!settings.autoScrollEnabled)
            .opacity(settings.autoScrollEnabled ? 1.0 : 0.5)
        }
    }

    /// Collapsible section to exclude/un-exclude the active app, pick from installed apps, or enter a bundle ID.
    private var exclusionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    coordinator.showExclusionsSection.toggle()
                }
                if coordinator.showExclusionsSection {
                    coordinator.refreshInstalledApps()
                }
            } label: {
                HStack {
                    Text("Excluded Apps (\(settings.excludedBundleIDs.count))")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Image(systemName: coordinator.showExclusionsSection ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if coordinator.showExclusionsSection {
                if let appName = coordinator.lastExternalAppName,
                   let bundleID = coordinator.lastExternalBundleID {
                    let isExcluded = settings.excludedBundleIDs.contains(bundleID)
                    Button(isExcluded ? "Remove \(appName) from Exclusions" : "Exclude \(appName)") {
                        coordinator.toggleLastExternalAppExclusion()
                    }
                    .controlSize(.small)
                }

                Menu {
                    if coordinator.installedApps.isEmpty {
                        Text("No installed apps found")
                    } else {
                        ForEach(coordinator.installedApps) { app in
                            let isExcluded = settings.excludedBundleIDs.contains(app.bundleID)
                            Button {
                                coordinator.toggleExcludedBundleID(app.bundleID)
                            } label: {
                                if isExcluded {
                                    Label(app.name, systemImage: "checkmark")
                                } else {
                                    Text(app.name)
                                }
                            }
                        }
                    }
                } label: {
                    Label("Add App from Mac…", systemImage: "plus.app")
                }
                .controlSize(.small)

                HStack(spacing: 6) {
                    TextField("com.example.app", text: $coordinator.newBundleIDInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    Button("Add") {
                        coordinator.addExcludedBundleID(coordinator.newBundleIDInput)
                        coordinator.newBundleIDInput = ""
                    }
                    .controlSize(.small)
                    .disabled(coordinator.newBundleIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !settings.excludedBundleIDs.isEmpty {
                    if settings.excludedBundleIDs.count <= 4 {
                        excludedAppsListContent
                    } else {
                        ScrollView {
                            excludedAppsListContent
                        }
                        .frame(height: 112)
                    }
                }
            }
        }
    }

    /// Renders each excluded bundle identifier with its resolved app name and remove button.
    private var excludedAppsListContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(settings.excludedBundleIDs, id: \.self) { id in
                HStack(spacing: 6) {
                    if let name = coordinator.excludedAppDisplayName(for: id) {
                        Text("\(name) (\(id))")
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text(id)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button {
                        coordinator.removeExcludedBundleID(id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Remove \(id)")
                }
            }
        }
        .padding(.top, 2)
    }

    /// Bottom controls for Launch at Login, resetting defaults, and quitting ScrollCraft.
    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Launch at login", isOn: Binding(
                get: { settings.launchAtLogin },
                set: { settings.setLaunchAtLogin($0) }
            ))
            .font(.subheadline)
            .disabled(Bundle.main.bundleURL.pathExtension != "app")

            HStack {
                Button("Reset Defaults") {
                    settings.resetDefaults()
                }
                .controlSize(.small)

                Spacer()

                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .controlSize(.small)
            }
        }
    }

    /// Creates a two-way SwiftUI binding directly into the currently selected `DeviceScrollProfile` property.
    private func profileBinding<T>(
        for profile: DeviceScrollProfile,
        keyPath: WritableKeyPath<DeviceScrollProfile, T>
    ) -> Binding<T> {
        Binding(
            get: {
                coordinator.currentSelectedProfile()[keyPath: keyPath]
            },
            set: { newValue in
                var updated = coordinator.currentSelectedProfile()
                updated[keyPath: keyPath] = newValue
                settings.updateProfile(updated)
            }
        )
    }

    /// Reusable labeled slider row displaying the title and formatted right-aligned numeric readout.
    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(valueText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
                .controlSize(.small)
        }
    }

    /// Full-color app icon badge reflecting active, paused, or attention-needed state.
    private var headerLogoImage: NSImage {
        let hasIssue = !coordinator.isAccessibilityGranted || !coordinator.isTapRunning
        return ScrollCraftLogo.headerImage(
            isEnabled: settings.isEnabled,
            hasIssue: hasIssue
        )
    }

    /// Status line rendered below the `ScrollCraft` header title.
    private var statusSubtitle: String {
        if !coordinator.isAccessibilityGranted || !coordinator.isTapRunning {
            return "Waiting for Accessibility permission"
        }
        if !settings.isEnabled {
            return "Paused"
        }
        return coordinator.isScrollingActive ? "Auto-scroll active" : "Device rules & auto-scroll active"
    }
}
