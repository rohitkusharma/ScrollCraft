import AppKit
import AutoScrollCore
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var settings: AutoScrollSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if !coordinator.isAccessibilityGranted || !coordinator.isTapRunning {
                permissionBanner
            }

            Divider()

            controlsSection

            Divider()

            exclusionsSection

            Divider()

            footerSection
        }
        .padding(14)
        .frame(width: 320)
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            Image(systemName: statusIconName)
                .font(.title2)
                .foregroundStyle(statusColor)

            VStack(alignment: .leading, spacing: 2) {
                Text("AutoScroll")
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

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.circle.fill")
                    .foregroundStyle(.orange)
                Text("Accessibility Permission Needed")
                    .font(.subheadline.weight(.semibold))
            }
            Text("AutoScroll needs Accessibility access to detect middle-mouse clicks and scroll smoothly across apps.")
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

    private var controlsSection: some View {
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
                title: "Scroll Speed",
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
                Toggle("Smart link & tab passthrough", isOn: $settings.smartPassthrough)
                    .font(.subheadline)
                Toggle("Show floating origin reticle", isOn: $settings.showReticle)
                    .font(.subheadline)
                Toggle("Reverse scroll direction", isOn: $settings.reverseDirection)
                    .font(.subheadline)
                Toggle("Launch at login", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { settings.setLaunchAtLogin($0) }
                ))
                .font(.subheadline)
                .disabled(Bundle.main.bundleURL.pathExtension != "app")
            }
        }
    }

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

    private var footerSection: some View {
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

    private var statusIconName: String {
        if !coordinator.isAccessibilityGranted || !coordinator.isTapRunning {
            return "exclamationmark.triangle.fill"
        }
        return settings.isEnabled ? "arrow.up.and.down.circle.fill" : "pause.circle"
    }

    private var statusColor: Color {
        if !coordinator.isAccessibilityGranted || !coordinator.isTapRunning {
            return .orange
        }
        return settings.isEnabled ? .accentColor : .secondary
    }

    private var statusSubtitle: String {
        if !coordinator.isAccessibilityGranted || !coordinator.isTapRunning {
            return "Waiting for Accessibility permission"
        }
        if !settings.isEnabled {
            return "Paused"
        }
        return coordinator.isScrollingActive ? "Scrolling active" : "Middle-click or hold to scroll"
    }
}
