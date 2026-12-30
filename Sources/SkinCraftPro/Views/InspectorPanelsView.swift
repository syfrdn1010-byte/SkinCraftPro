import SwiftUI

/// Right-hand SkinFiner-style Inspector Panels covering:
/// 1. Auto Skin Mask (Auto Select Kulit Wajah)
/// 2. Skin Smoothing & Repair (Perbaiki Kulit)
/// 3. Blemish & Acne Removal (Hilangkan Jerawat)
/// 4. Makeup Enhancement (Perbaiki Makeup)
/// 5. Skin Tone & Color Grading
/// 6. Studio & Custom Presets
private final class PresetFormState: ObservableObject {
    @Published var newPresetName: String = ""
    @Published var showingSavePresetField: Bool = false
}

public struct InspectorPanelsView: View {
    @ObservedObject var vm: RetouchEditorViewModel
    @StateObject private var presetForm = PresetFormState()

    public init(vm: RetouchEditorViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Segmented Studio Tab Bar
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                ForEach(InspectorTab.allCases) { tab in
                    Button {
                        vm.activeTab = tab
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 13, weight: .semibold))
                            Text(tab.rawValue)
                                .font(.system(size: 10, weight: .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(vm.activeTab == tab ? Color.pink.opacity(0.24) : Color.white.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(vm.activeTab == tab ? Color.pink.opacity(0.8) : Color.clear, lineWidth: 1)
                        )
                        .foregroundStyle(vm.activeTab == tab ? Color.white : Color.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
            .background(Color(red: 0.14, green: 0.145, blue: 0.16))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch vm.activeTab {
                    case .skinMask:
                        skinMaskSection
                    case .smooth:
                        skinSmoothingSection
                    case .acne:
                        acneRemovalSection
                    case .makeup:
                        makeupSection
                    case .tone:
                        skinToneSection
                    case .presets:
                        presetsSection
                    }
                }
                .padding(14)
            }
        }
        .background(Color(red: 0.13, green: 0.135, blue: 0.148))
    }

    // MARK: - 1. Auto Skin Mask Panel (Auto Select Kulit Wajah)

    private var skinMaskSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Auto Select Kulit Orang", subtitle: "Apple Vision Face + Body Pose + Anti-Clothing Collar Stop")

            HStack(spacing: 8) {
                Button {
                    vm.runAutoFaceAndSkinDetection()
                } label: {
                    Label("Auto Detect Face", systemImage: "faceid")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.pink)
                .disabled(vm.originalCGImage == nil || vm.isAnalyzingFace)

                Toggle(isOn: $vm.settings.skinMask.showMaskOverlay) {
                    Label("Show Mask", systemImage: "eye")
                }
                .toggleStyle(.button)
                .tint(.pink)
            }

            if let analysis = vm.faceAnalysis {
                HStack(spacing: 6) {
                    detectionBadge(text: "Face \(analysis.faces.count)", active: analysis.hasFaces)
                    detectionBadge(text: "Pose", active: analysis.hasBodyPose)
                    detectionBadge(text: "Anti-Baju", active: analysis.skinProfile.hasClothingSample)
                    detectionBadge(text: "Anti-Hair", active: analysis.skinProfile.hasHairSample)
                }
            }

            GroupBox("Human Skin Area (Bukan Warna Baju)") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Selection Area", selection: $vm.settings.skinMask.selectionScope) {
                        ForEach(SkinSelectionScope.allCases) { scope in
                            Text(scope.rawValue).tag(scope)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(scopeHintText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Toggle("Enable Auto Human Skin Mask", isOn: $vm.settings.skinMask.autoDetectEnabled)
                    Toggle("Anti-Clothing & Hair Guard", isOn: $vm.settings.skinMask.excludeHairAndClothing)
                    Toggle("Auto-Protect Eyes & Eyebrows", isOn: $vm.settings.skinMask.excludeEyesAndBrows)
                    Toggle("Auto-Protect Lips & Teeth", isOn: $vm.settings.skinMask.excludeLips)

                    Divider()

                    StudioSlider(title: "Collar & Edge Barrier", value: $vm.settings.skinMask.edgeBarrierStrength, defaultValue: 0.72, accent: .pink, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Skin Sensitivity", value: $vm.settings.skinMask.sensitivity, defaultValue: 0.58, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Color Range Tolerance", value: $vm.settings.skinMask.colorTolerance, defaultValue: 0.45, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Mask Edge Feather", value: $vm.settings.skinMask.feather, defaultValue: 0.35, onStart: vm.pushUndoSnapshot)
                    if vm.settings.skinMask.showMaskOverlay {
                        StudioSlider(title: "Overlay Opacity", value: $vm.settings.skinMask.overlayOpacity, defaultValue: 0.48, onStart: vm.pushUndoSnapshot)
                    }
                }
                .padding(.vertical, 4)
            }

            GroupBox("Manual Skin Mask Brush") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Button {
                            vm.activeTool = .maskAdd
                            vm.settings.skinMask.showMaskOverlay = true
                        } label: {
                            Label("Add Skin (+)", systemImage: "paintbrush.pointed")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(vm.activeTool == .maskAdd ? Color.pink : Color.secondary)

                        Button {
                            vm.activeTool = .maskErase
                            vm.settings.skinMask.showMaskOverlay = true
                        } label: {
                            Label("Erase Skin (-)", systemImage: "eraser")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(vm.activeTool == .maskErase ? Color.cyan : Color.secondary)
                    }

                    StudioSlider(title: "Brush Size", value: $vm.brushRadiusNorm, range: 0.005...0.09, defaultValue: 0.024, percentScale: 1000)
                    StudioSlider(title: "Brush Hardness", value: $vm.brushHardness, defaultValue: 0.45)
                    StudioSlider(title: "Brush Opacity", value: $vm.brushOpacity, defaultValue: 0.85)

                    Button(role: .destructive) {
                        vm.resetManualSkinMask()
                    } label: {
                        Label("Clear Manual Brush Strokes", systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var scopeHintText: String {
        switch vm.settings.skinMask.selectionScope {
        case .faceOnly:
            return "Hanya kulit wajah (kontur wajah Vision) — 0% mengenai baju, hijab, atau latar."
        case .faceAndNeck:
            return "Wajah & leher dengan geodesic collar-stop — otomatis berhenti di kerah baju."
        case .faceAndBody:
            return "Wajah, leher & lengan terbuka (Body Pose) — tetap memblokir baju torso & latar."
        }
    }

    private func detectionBadge(text: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(active ? Color.green : Color.gray.opacity(0.5))
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(active ? Color.white : Color.secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(active ? Color.white.opacity(0.10) : Color.white.opacity(0.03))
        )
    }

    // MARK: - 2. Skin Smoothing & Repair (Perbaiki Kulit)

    private var skinSmoothingSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Perbaiki Kulit", subtitle: "Texture-Preserving Frequency Separation")

            GroupBox("Auto-Texture Smoothing") {
                VStack(spacing: 10) {
                    StudioSlider(title: "Overall Smoothness", value: $vm.settings.smoothing.overallSmoothness, defaultValue: 0.45, accent: .pink, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Fine Texture Smooth", value: $vm.settings.smoothing.fineTexture, defaultValue: 0.35, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Medium Defects", value: $vm.settings.smoothing.mediumDefects, defaultValue: 0.50, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Large Unevenness", value: $vm.settings.smoothing.largeUnevenness, defaultValue: 0.30, onStart: vm.pushUndoSnapshot)
                    Divider()
                    StudioSlider(title: "Preserve Natural Pores", value: $vm.settings.smoothing.preservePores, defaultValue: 0.72, accent: .mint, onStart: vm.pushUndoSnapshot)
                }
                .padding(.vertical, 4)
            }

            GroupBox("Skin Imperfection Repair") {
                VStack(spacing: 10) {
                    StudioSlider(title: "Remove Oil Shine (De-Shine)", value: $vm.settings.smoothing.deShine, defaultValue: 0.25, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Reduce Redness / Irritation", value: $vm.settings.smoothing.reduceRedness, defaultValue: 0.20, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Under-Eye Dark Circles", value: $vm.settings.smoothing.underEyeBrighten, defaultValue: 0.30, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Soften Wrinkles & Lines", value: $vm.settings.smoothing.wrinkleSoften, defaultValue: 0.20, onStart: vm.pushUndoSnapshot)
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - 3. Acne & Blemish Removal (Hilangkan Jerawat)

    private var acneRemovalSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Hilangkan Jerawat", subtitle: "Automatic Acne Detection & Manual Spot Healing")

            GroupBox("Auto Acne & Blemish Removal") {
                VStack(spacing: 10) {
                    StudioSlider(title: "Auto Acne Removal", value: $vm.settings.blemish.autoAcneRemoval, defaultValue: 0.45, accent: .orange, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Blemish Sensitivity", value: $vm.settings.blemish.spotSensitivity, defaultValue: 0.55, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Acne Diameter Scale", value: $vm.settings.blemish.acneSize, defaultValue: 0.50, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Inflamed Redness Focus", value: $vm.settings.blemish.rednessFocus, defaultValue: 0.60, onStart: vm.pushUndoSnapshot)
                }
                .padding(.vertical, 4)
            }

            GroupBox("Manual Spot Healing Brush") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Click directly on stubborn pimples, acne scars, or spots on the portrait to heal with surrounding skin texture.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button {
                        vm.activeTool = (vm.activeTool == .spotHeal) ? .inspect : .spotHeal
                    } label: {
                        Label(
                            vm.activeTool == .spotHeal ? "Spot Heal Active (Click Canvas)" : "Activate Acne Heal Brush (J)",
                            systemImage: "bandage.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(vm.activeTool == .spotHeal ? Color.yellow : Color.pink)

                    StudioSlider(title: "Heal Brush Size", value: $vm.brushRadiusNorm, range: 0.005...0.06, defaultValue: 0.018, percentScale: 1000)
                    StudioSlider(title: "Heal Blend Strength", value: $vm.healSpotStrength, defaultValue: 0.92)

                    HStack {
                        Text("Healed Spots: \(vm.settings.blemish.manualSpots.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Undo Spot") { vm.removeLastHealSpot() }
                            .disabled(vm.settings.blemish.manualSpots.isEmpty)
                        Button("Clear All", role: .destructive) { vm.clearAllHealSpots() }
                            .disabled(vm.settings.blemish.manualSpots.isEmpty)
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - 4. Makeup Enhancement (Perbaiki Makeup)

    private var makeupSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Perbaiki Makeup", subtitle: "Klik ON/OFF pada setiap fitur makeup untuk aktif/nonaktif cepat")

            // Lips
            ToggleableSectionBox(
                title: "Lips (Bibir)",
                isOn: $vm.settings.makeup.lipsEnabled,
                onToggle: { enabled in
                    vm.pushUndoSnapshot()
                    if enabled && vm.settings.makeup.lipIntensity < 0.01 {
                        vm.settings.makeup.lipIntensity = 0.35
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    StudioSlider(title: "Lipstick Intensity", value: $vm.settings.makeup.lipIntensity, defaultValue: 0.35, accent: .pink, onStart: vm.pushUndoSnapshot)
                    SwatchPickerRow(
                        label: "Lip Shade",
                        swatches: [.lipNaturalRose, .lipCoralPeach, .lipClassicRed, .lipBerryPlum, .lipNudePink],
                        selected: $vm.settings.makeup.lipColor
                    )
                    StudioSlider(title: "Lip Gloss / Shine", value: $vm.settings.makeup.lipGloss, defaultValue: 0.15, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Lip Line Smoothing", value: $vm.settings.makeup.lipSmoothing, defaultValue: 0.20, onStart: vm.pushUndoSnapshot)
                }
            }

            // Cheek Blush
            ToggleableSectionBox(
                title: "Cheek Blush (Perona Pipi)",
                isOn: $vm.settings.makeup.blushEnabled,
                onToggle: { enabled in
                    vm.pushUndoSnapshot()
                    if enabled && vm.settings.makeup.blushIntensity < 0.01 {
                        vm.settings.makeup.blushIntensity = 0.28
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Placement", selection: $vm.settings.makeup.blushStyle) {
                        ForEach(BlushStyle.allCases) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)

                    StudioSlider(title: "Blush Intensity", value: $vm.settings.makeup.blushIntensity, defaultValue: 0.28, accent: .pink, onStart: vm.pushUndoSnapshot)
                    SwatchPickerRow(
                        label: "Blush Tone",
                        swatches: [.blushSoftRose, .blushWarmPeach, .blushTerracotta],
                        selected: $vm.settings.makeup.blushColor
                    )
                }
            }

            // Eyes & Brows
            ToggleableSectionBox(
                title: "Eyes & Eyebrows (Mata & Alis)",
                isOn: $vm.settings.makeup.eyesEnabled,
                onToggle: { enabled in
                    vm.pushUndoSnapshot()
                    let m = vm.settings.makeup
                    let allZero = m.eyeBrighten < 0.01 && m.irisClarity < 0.01 && m.eyeshadowIntensity < 0.01 && m.eyelinerIntensity < 0.01 && m.eyebrowEnhance < 0.01
                    if enabled && allZero {
                        vm.settings.makeup.eyeBrighten = 0.30
                        vm.settings.makeup.irisClarity = 0.22
                        vm.settings.makeup.eyebrowEnhance = 0.18
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    StudioSlider(title: "Eye Brighten (Sclera)", value: $vm.settings.makeup.eyeBrighten, defaultValue: 0.25, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Iris Clarity & Sparkle", value: $vm.settings.makeup.irisClarity, defaultValue: 0.20, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Eyeshadow Intensity", value: $vm.settings.makeup.eyeshadowIntensity, defaultValue: 0.0, onStart: vm.pushUndoSnapshot)
                    SwatchPickerRow(
                        label: "Shadow Shade",
                        swatches: [.shadowChampagne, .shadowRoseGold, .shadowSmokyTaupe],
                        selected: $vm.settings.makeup.eyeshadowColor
                    )
                    StudioSlider(title: "Eyeliner / Lash Line", value: $vm.settings.makeup.eyelinerIntensity, defaultValue: 0.0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Eyebrow Definition", value: $vm.settings.makeup.eyebrowEnhance, defaultValue: 0.15, onStart: vm.pushUndoSnapshot)
                }
            }

            // Teeth & Contour/Highlight
            ToggleableSectionBox(
                title: "Teeth & Face Sculpting",
                isOn: $vm.settings.makeup.sculptEnabled,
                onToggle: { enabled in
                    vm.pushUndoSnapshot()
                    let m = vm.settings.makeup
                    let allZero = m.teethWhitening < 0.01 && m.contourIntensity < 0.01 && m.highlightIntensity < 0.01
                    if enabled && allZero {
                        vm.settings.makeup.teethWhitening = 0.25
                        vm.settings.makeup.contourIntensity = 0.18
                        vm.settings.makeup.highlightIntensity = 0.20
                    }
                }
            ) {
                VStack(spacing: 10) {
                    StudioSlider(title: "Teeth Whitening", value: $vm.settings.makeup.teethWhitening, defaultValue: 0.20, accent: .cyan, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Cheek & Jaw Contour", value: $vm.settings.makeup.contourIntensity, defaultValue: 0.0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Nose & Cheek Highlight", value: $vm.settings.makeup.highlightIntensity, defaultValue: 0.0, onStart: vm.pushUndoSnapshot)
                }
            }
        }
    }

    // MARK: - 5. Skin Tone & Color Grading

    private var skinToneSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Skin Tone & Glow", subtitle: "Uniform Complexion & Studio Color Grading")

            GroupBox("Tone Harmonization") {
                VStack(spacing: 10) {
                    StudioSlider(title: "Even Skin Tone", value: $vm.settings.skinTone.evenSkinTone, defaultValue: 0.35, accent: .orange, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Rosy Healthy Glow", value: $vm.settings.skinTone.rosyGlow, defaultValue: 0.0, accent: .pink, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Golden Tan / Bronze", value: $vm.settings.skinTone.tanBronze, defaultValue: 0.0, accent: .brown, onStart: vm.pushUndoSnapshot)
                }
                .padding(.vertical, 4)
            }

            GroupBox("Skin Color Balance") {
                VStack(spacing: 10) {
                    StudioSlider(title: "Warmth (Cool ↔ Warm)", value: $vm.settings.skinTone.warmth, range: -1...1, defaultValue: 0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Tint (Green ↔ Pink)", value: $vm.settings.skinTone.tint, range: -1...1, defaultValue: 0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Skin Brightness", value: $vm.settings.skinTone.brightness, range: -1...1, defaultValue: 0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Skin Contrast", value: $vm.settings.skinTone.contrast, range: -1...1, defaultValue: 0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Skin Saturation", value: $vm.settings.skinTone.saturation, range: -1...1, defaultValue: 0, onStart: vm.pushUndoSnapshot)
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - 6. Presets Panel

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Studio Presets", subtitle: "One-Click SkinFiner-Style Looks")

            if presetForm.showingSavePresetField {
                HStack {
                    TextField("Preset name…", text: $presetForm.newPresetName)
                        .textFieldStyle(.roundedBorder)
                    Button("Save") {
                        vm.saveCurrentAsCustomPreset(name: presetForm.newPresetName)
                        presetForm.newPresetName = ""
                        presetForm.showingSavePresetField = false
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(presetForm.newPresetName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } else {
                Button {
                    presetForm.showingSavePresetField = true
                } label: {
                    Label("Save Current Settings as Preset", systemImage: "plus.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            ForEach(vm.presets) { preset in
                let isSelected = vm.activePresetID == preset.id
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(preset.name)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(preset.category)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.white.opacity(0.08), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                        Text(preset.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    if !preset.isBuiltIn {
                        Button(role: .destructive) {
                            vm.deleteCustomPreset(preset)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isSelected ? Color.pink.opacity(0.22) : Color.white.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isSelected ? Color.pink : Color.white.opacity(0.06), lineWidth: 1)
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    vm.applyPreset(preset)
                }
            }
        }
    }
}

// MARK: - Reusable Studio Controls

private struct PanelHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
private struct ToggleableSectionBox<Content: View>: View {
    let title: String
    @Binding var isOn: Bool
    var onToggle: (@MainActor (Bool) -> Void)? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        GroupBox {
            content()
                .padding(.vertical, 4)
                .opacity(isOn ? 1.0 : 0.42)
                .disabled(!isOn)
        } label: {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isOn ? Color.white : Color.secondary)
                Spacer()
                Button {
                    let next = !isOn
                    onToggle?(next)
                    isOn = next
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(isOn ? Color.white : Color.secondary.opacity(0.6))
                            .frame(width: 5, height: 5)
                        Text(isOn ? "ON" : "OFF")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(isOn ? Color.white : Color.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(isOn ? Color.pink : Color.white.opacity(0.10))
                    )
                }
                .buttonStyle(.plain)
                .help("Klik untuk aktifkan / matikan \(title)")
            }
        }
    }
}

@MainActor
private struct StudioSlider: View {
    let title: String
    @Binding var value: Float
    var range: ClosedRange<Float> = 0...1
    var defaultValue: Float = 0
    var percentScale: Float = 100
    var accent: Color = .accentColor
    var onStart: (@MainActor () -> Void)? = nil

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(Color.primary.opacity(0.92))
                    .onTapGesture(count: 2) {
                        onStart?()
                        value = defaultValue
                    }
                Spacer()
                Text(formattedValue)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { value = Float($0) }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                onEditingChanged: { editing in
                    if editing {
                        MainActor.assumeIsolated {
                            onStart?()
                        }
                    }
                }
            )
            .controlSize(.small)
            .tint(accent)
        }
        .help("Double-click label to reset to default")
    }

    private var formattedValue: String {
        let scaled = Int(round(value * percentScale))
        if range.lowerBound < 0 && scaled > 0 {
            return "+\(scaled)"
        }
        return "\(scaled)"
    }
}

private struct SwatchPickerRow: View {
    let label: String
    let swatches: [RGBColor]
    @Binding var selected: RGBColor

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            ForEach(swatches, id: \.self) { swatch in
                Circle()
                    .fill(swatch.swiftUIColor)
                    .frame(width: 18, height: 18)
                    .overlay(
                        Circle()
                            .stroke(selected == swatch ? Color.white : Color.white.opacity(0.25), lineWidth: selected == swatch ? 2 : 1)
                    )
                    .onTapGesture {
                        selected = swatch
                    }
            }
            ColorPicker("", selection: Binding(
                get: { selected.swiftUIColor },
                set: { selected = RGBColor.fromSwiftUI($0) }
            ), supportsOpacity: false)
            .labelsHidden()
            .frame(width: 24)
        }
    }
}
