import SwiftUI

/// Right-hand SkinFiner-style Inspector Panels covering:
/// 1. AI Beauty (Neural Diagnostics + 1-Click AI Beauty + Face Sculpt + Studio Relight)
/// 2. Auto Skin Mask (Auto Select Kulit Orang)
/// 3. Skin Smoothing & Repair (Perbaiki Kulit)
/// 4. Blemish & Acne Removal (Hilangkan Jerawat)
/// 5. Makeup Enhancement (Perbaiki Makeup)
/// 6. Skin Tone & Color Grading
/// 7. Studio & Custom Presets
/// Every feature section includes an interactive ON/OFF pill switch in its header.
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
            // Compact 4-column studio tab grid (7 tabs)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
                ForEach(InspectorTab.allCases) { tab in
                    Button {
                        vm.activeTab = tab
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 12, weight: .semibold))
                            Text(tab.rawValue)
                                .font(.system(size: 9.5, weight: .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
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
                    case .aiBeauty:
                        aiBeautySection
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

    // MARK: - 0. AI Beauty Panel (On-Device Apple Neural Engine + Metal GPU)

    private var aiBeautySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(
                title: "AI Beauty Engine",
                subtitle: "Analisis Kulit Otomatis, Face Sculpt & Studio Relight di Apple Silicon"
            )

            // AI Skin Diagnostic Card
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("AI Skin Diagnostic", systemImage: "cpu.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.pink)
                    Spacer()
                    Text("Score \(vm.aiDiagnostics.skinQualityScore)/100")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.pink.opacity(0.30)))
                }

                Text(vm.aiDiagnostics.summaryNote)
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if vm.originalCGImage != nil {
                    VStack(spacing: 5) {
                        diagnosticMeter(label: "Acne / Blemish", value: vm.aiDiagnostics.acneSeverity, tint: Color.orange)
                        diagnosticMeter(label: "T-Zone Oil Shine", value: vm.aiDiagnostics.oilShineLevel, tint: Color.yellow)
                        diagnosticMeter(label: "Under-Eye Shadow", value: vm.aiDiagnostics.darkCircleLevel, tint: Color.purple)
                        diagnosticMeter(label: "Redness", value: vm.aiDiagnostics.rednessLevel, tint: Color.pink)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.pink.opacity(0.28), lineWidth: 1))

            // 1-Click AI Auto Beauty Engine
            ToggleableSectionBox(
                title: "AI Auto Beauty Engine",
                isOn: $vm.settings.aiBeauty.enabled,
                onToggle: { _ in vm.pushUndoSnapshot() }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                        ForEach(AIBeautyStyle.allCases) { style in
                            let selected = vm.settings.aiBeauty.style == style
                            Button {
                                vm.settings.aiBeauty.style = style
                                if vm.originalCGImage != nil {
                                    vm.runAIBeautyAuto(style: style, strength: vm.settings.aiBeauty.masterStrength)
                                }
                            } label: {
                                Text(style.rawValue)
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7)
                                            .fill(selected ? Color.pink.opacity(0.32) : Color.white.opacity(0.06))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7)
                                            .stroke(selected ? Color.pink : Color.white.opacity(0.08), lineWidth: 1)
                                    )
                                    .foregroundStyle(selected ? Color.white : Color.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text(vm.settings.aiBeauty.style.summary)
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)

                    StudioSlider(
                        title: "AI Beauty Strength",
                        value: $vm.settings.aiBeauty.masterStrength,
                        defaultValue: 0.70,
                        accent: Color.pink,
                        onStart: vm.pushUndoSnapshot
                    )

                    Button {
                        vm.runAIBeautyAuto()
                    } label: {
                        Label("Apply 1-Click AI Beauty", systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.pink)
                    .disabled(vm.originalCGImage == nil || vm.isAnalyzingFace)
                }
            }

            // AI Landmark Face Sculpt & Reshape
            ToggleableSectionBox(
                title: "AI Face Sculpt & Reshape",
                isOn: $vm.settings.aiBeauty.faceReshapeEnabled,
                onToggle: { enabled in
                    vm.pushUndoSnapshot()
                    let ai = vm.settings.aiBeauty
                    let allZero = ai.slimFace < 0.01 && ai.eyeEnlarge < 0.01 && ai.noseSlim < 0.01 && ai.chinSculpt < 0.01 && ai.smileLift < 0.01
                    if enabled && allZero {
                        vm.settings.aiBeauty.enabled = true
                        vm.settings.aiBeauty.slimFace = 0.22
                        vm.settings.aiBeauty.eyeEnlarge = 0.14
                        vm.settings.aiBeauty.noseSlim = 0.12
                        vm.settings.aiBeauty.chinSculpt = 0.10
                        vm.settings.aiBeauty.smileLift = 0.10
                    }
                }
            ) {
                VStack(spacing: 10) {
                    StudioSlider(title: "Slim Face / V-Line", value: $vm.settings.aiBeauty.slimFace, defaultValue: 0.0, accent: Color.pink, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Eye Enlarge (Mata)", value: $vm.settings.aiBeauty.eyeEnlarge, defaultValue: 0.0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Nose Slim (Hidung)", value: $vm.settings.aiBeauty.noseSlim, defaultValue: 0.0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "V-Chin Sculpt (Dagu)", value: $vm.settings.aiBeauty.chinSculpt, defaultValue: 0.0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Smile Lift (Senyum)", value: $vm.settings.aiBeauty.smileLift, defaultValue: 0.0, onStart: vm.pushUndoSnapshot)
                }
            }

            // AI Contour Wajah (Cheekbone, Jawline, Nose Highlight)
            ToggleableSectionBox(
                title: "AI Contour Wajah",
                isOn: $vm.settings.makeup.sculptEnabled,
                onToggle: { enabled in
                    vm.pushUndoSnapshot()
                    let m = vm.settings.makeup
                    if enabled && m.contourIntensity < 0.01 && m.highlightIntensity < 0.01 {
                        vm.settings.makeup.contourIntensity = 0.26
                        vm.settings.makeup.highlightIntensity = 0.28
                    }
                }
            ) {
                VStack(spacing: 10) {
                    StudioSlider(title: "Contour Pipi & Rahang", value: $vm.settings.makeup.contourIntensity, defaultValue: 0.26, accent: Color.orange, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Highlight Hidung & Pipi", value: $vm.settings.makeup.highlightIntensity, defaultValue: 0.28, accent: Color.yellow, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Teeth Whitening (Gigi)", value: $vm.settings.makeup.teethWhitening, defaultValue: 0.20, accent: Color.cyan, onStart: vm.pushUndoSnapshot)
                }
            }

            // AI Blush On (Perona Pipi Otomatis Mengikuti Tulang Pipi)
            ToggleableSectionBox(
                title: "AI Blush On",
                isOn: $vm.settings.makeup.blushEnabled,
                onToggle: { enabled in
                    vm.pushUndoSnapshot()
                    if enabled && vm.settings.makeup.blushIntensity < 0.01 {
                        vm.settings.makeup.blushIntensity = 0.28
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Blush Style", selection: $vm.settings.makeup.blushStyle) {
                        ForEach(BlushStyle.allCases) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)

                    StudioSlider(title: "Blush On Intensity", value: $vm.settings.makeup.blushIntensity, defaultValue: 0.28, accent: Color.pink, onStart: vm.pushUndoSnapshot)
                    SwatchPickerRow(
                        label: "Warna Blush",
                        swatches: [.blushSoftRose, .blushWarmPeach, .blushTerracotta],
                        selected: $vm.settings.makeup.blushColor
                    )
                }
            }

            // AI Skin Tone (Ratakan & Percantik Warna Kulit)
            ToggleableSectionBox(
                title: "AI Skin Tone",
                isOn: Binding(
                    get: { vm.settings.skinTone.harmonizationEnabled || vm.settings.skinTone.colorBalanceEnabled },
                    set: { enabled in
                        vm.settings.skinTone.harmonizationEnabled = enabled
                        vm.settings.skinTone.colorBalanceEnabled = enabled
                    }
                ),
                onToggle: { enabled in
                    vm.pushUndoSnapshot()
                    if enabled && vm.settings.skinTone.evenSkinTone < 0.01 {
                        vm.settings.skinTone.evenSkinTone = 0.38
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
                        ForEach(["Natural", "Fair Bright", "Rosy Glow", "Golden Tan"], id: \.self) { toneName in
                            Button {
                                vm.applyQuickAISkinTone(preset: toneName)
                            } label: {
                                Text(toneName)
                                    .font(.caption2.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.07)))
                                    .foregroundStyle(Color.white)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    StudioSlider(title: "Even Skin Tone", value: $vm.settings.skinTone.evenSkinTone, defaultValue: 0.38, accent: Color.orange, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Skin Brightness", value: $vm.settings.skinTone.brightness, range: -1...1, defaultValue: 0.0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Warmth (Cool ↔ Warm)", value: $vm.settings.skinTone.warmth, range: -1...1, defaultValue: 0.0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Rosy Glow", value: $vm.settings.skinTone.rosyGlow, defaultValue: 0.0, accent: Color.pink, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Golden Tan / Bronze", value: $vm.settings.skinTone.tanBronze, defaultValue: 0.0, accent: Color.brown, onStart: vm.pushUndoSnapshot)
                }
            }

            // AI Studio 3D Relight & Glass Skin Radiance
            ToggleableSectionBox(
                title: "AI Studio Relight & Glow",
                isOn: $vm.settings.aiBeauty.radianceEnabled,
                onToggle: { enabled in
                    vm.pushUndoSnapshot()
                    let ai = vm.settings.aiBeauty
                    let allZero = ai.studioRelight < 0.01 && ai.glassSkinGlow < 0.01 && ai.smartDetailClarity < 0.01
                    if enabled && allZero {
                        vm.settings.aiBeauty.enabled = true
                        vm.settings.aiBeauty.studioRelight = 0.30
                        vm.settings.aiBeauty.glassSkinGlow = 0.28
                        vm.settings.aiBeauty.smartDetailClarity = 0.25
                    }
                }
            ) {
                VStack(spacing: 10) {
                    StudioSlider(title: "AI 3D Studio Relight", value: $vm.settings.aiBeauty.studioRelight, defaultValue: 0.0, accent: Color.orange, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "AI Glass Skin Glow", value: $vm.settings.aiBeauty.glassSkinGlow, defaultValue: 0.0, accent: Color.pink, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "AI Smart Detail Clarity", value: $vm.settings.aiBeauty.smartDetailClarity, defaultValue: 0.0, accent: Color.cyan, onStart: vm.pushUndoSnapshot)
                }
            }
        }
    }

    private func diagnosticMeter(label: String, value: Float, tint: Color) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(Color.secondary)
                .frame(width: 96, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(tint)
                        .frame(width: max(3, g.size.width * CGFloat(max(0, min(1, value)))))
                }
            }
            .frame(height: 5)
            Text("\(Int(round(value * 100)))%")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(Color.secondary)
                .frame(width: 30, alignment: .trailing)
        }
    }

    // MARK: - 1. Auto Skin Mask Panel (Auto Select Kulit Orang)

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
                .tint(Color.pink)
                .disabled(vm.originalCGImage == nil || vm.isAnalyzingFace)

                Toggle(isOn: $vm.settings.skinMask.showMaskOverlay) {
                    Label("Show Mask", systemImage: "eye")
                }
                .toggleStyle(.button)
                .tint(Color.pink)
            }

            if let analysis = vm.faceAnalysis {
                HStack(spacing: 6) {
                    detectionBadge(text: "Face \(analysis.faces.count)", active: analysis.hasFaces)
                    detectionBadge(text: "Pose", active: analysis.hasBodyPose)
                    detectionBadge(text: "Anti-Baju", active: analysis.skinProfile.hasClothingSample)
                    detectionBadge(text: "Anti-Hair", active: analysis.skinProfile.hasHairSample)
                }
            }

            ToggleableSectionBox(
                title: "Human Skin Area (Bukan Warna Baju)",
                isOn: $vm.settings.skinMask.autoDetectEnabled,
                onToggle: { _ in vm.pushUndoSnapshot() }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Selection Area", selection: $vm.settings.skinMask.selectionScope) {
                        ForEach(SkinSelectionScope.allCases) { scope in
                            Text(scope.rawValue).tag(scope)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(scopeHintText)
                        .font(.caption2)
                        .foregroundStyle(Color.secondary)

                    Toggle("Anti-Clothing & Hair Guard", isOn: $vm.settings.skinMask.excludeHairAndClothing)
                    Toggle("Auto-Protect Eyes & Eyebrows", isOn: $vm.settings.skinMask.excludeEyesAndBrows)
                    Toggle("Auto-Protect Lips & Teeth", isOn: $vm.settings.skinMask.excludeLips)

                    Divider()

                    StudioSlider(title: "Collar & Edge Barrier", value: $vm.settings.skinMask.edgeBarrierStrength, defaultValue: 0.72, accent: Color.pink, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Skin Sensitivity", value: $vm.settings.skinMask.sensitivity, defaultValue: 0.58, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Color Range Tolerance", value: $vm.settings.skinMask.colorTolerance, defaultValue: 0.45, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Mask Edge Feather", value: $vm.settings.skinMask.feather, defaultValue: 0.35, onStart: vm.pushUndoSnapshot)
                    if vm.settings.skinMask.showMaskOverlay {
                        StudioSlider(title: "Overlay Opacity", value: $vm.settings.skinMask.overlayOpacity, defaultValue: 0.48, onStart: vm.pushUndoSnapshot)
                    }
                }
            }

            ToggleableSectionBox(
                title: "Manual Skin Mask Brush",
                isOn: $vm.settings.skinMask.manualMaskEnabled,
                onToggle: { _ in vm.pushUndoSnapshot() }
            ) {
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

            ToggleableSectionBox(
                title: "Auto-Texture Smoothing",
                isOn: $vm.settings.smoothing.textureSmoothingEnabled,
                onToggle: { enabled in
                    vm.pushUndoSnapshot()
                    if enabled && vm.settings.smoothing.overallSmoothness < 0.01 {
                        vm.settings.smoothing.overallSmoothness = 0.45
                        vm.settings.smoothing.fineTexture = 0.35
                        vm.settings.smoothing.mediumDefects = 0.50
                    }
                }
            ) {
                VStack(spacing: 10) {
                    StudioSlider(title: "Overall Smoothness", value: $vm.settings.smoothing.overallSmoothness, defaultValue: 0.45, accent: Color.pink, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Fine Texture Smooth", value: $vm.settings.smoothing.fineTexture, defaultValue: 0.35, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Medium Defects", value: $vm.settings.smoothing.mediumDefects, defaultValue: 0.50, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Large Unevenness", value: $vm.settings.smoothing.largeUnevenness, defaultValue: 0.30, onStart: vm.pushUndoSnapshot)
                    Divider()
                    StudioSlider(title: "Preserve Natural Pores", value: $vm.settings.smoothing.preservePores, defaultValue: 0.72, accent: Color.mint, onStart: vm.pushUndoSnapshot)
                }
            }

            ToggleableSectionBox(
                title: "Skin Imperfection Repair",
                isOn: $vm.settings.smoothing.imperfectionRepairEnabled,
                onToggle: { enabled in
                    vm.pushUndoSnapshot()
                    let s = vm.settings.smoothing
                    let allZero = s.deShine < 0.01 && s.reduceRedness < 0.01 && s.underEyeBrighten < 0.01 && s.wrinkleSoften < 0.01
                    if enabled && allZero {
                        vm.settings.smoothing.deShine = 0.25
                        vm.settings.smoothing.reduceRedness = 0.20
                        vm.settings.smoothing.underEyeBrighten = 0.30
                        vm.settings.smoothing.wrinkleSoften = 0.20
                    }
                }
            ) {
                VStack(spacing: 10) {
                    StudioSlider(title: "Remove Oil Shine (De-Shine)", value: $vm.settings.smoothing.deShine, defaultValue: 0.25, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Reduce Redness / Irritation", value: $vm.settings.smoothing.reduceRedness, defaultValue: 0.20, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Under-Eye Dark Circles", value: $vm.settings.smoothing.underEyeBrighten, defaultValue: 0.30, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Soften Wrinkles & Lines", value: $vm.settings.smoothing.wrinkleSoften, defaultValue: 0.20, onStart: vm.pushUndoSnapshot)
                }
            }
        }
    }

    // MARK: - 3. Acne & Blemish Removal (Hilangkan Jerawat)

    private var acneRemovalSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Hilangkan Jerawat", subtitle: "Automatic Acne Detection & Manual Spot Healing")

            ToggleableSectionBox(
                title: "Auto Acne & Blemish Removal",
                isOn: $vm.settings.blemish.autoAcneEnabled,
                onToggle: { enabled in
                    vm.pushUndoSnapshot()
                    if enabled && vm.settings.blemish.autoAcneRemoval < 0.01 {
                        vm.settings.blemish.autoAcneRemoval = 0.50
                    }
                }
            ) {
                VStack(spacing: 10) {
                    StudioSlider(title: "Auto Acne Removal", value: $vm.settings.blemish.autoAcneRemoval, defaultValue: 0.45, accent: Color.orange, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Blemish Sensitivity", value: $vm.settings.blemish.spotSensitivity, defaultValue: 0.55, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Acne Diameter Scale", value: $vm.settings.blemish.acneSize, defaultValue: 0.50, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Inflamed Redness Focus", value: $vm.settings.blemish.rednessFocus, defaultValue: 0.60, onStart: vm.pushUndoSnapshot)
                }
            }

            ToggleableSectionBox(
                title: "Manual Spot Healing Brush",
                isOn: $vm.settings.blemish.manualSpotsEnabled,
                onToggle: { _ in vm.pushUndoSnapshot() }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Click directly on stubborn pimples, acne scars, or spots on the portrait to heal with surrounding skin texture.")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)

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
                            .foregroundStyle(Color.secondary)
                        Spacer()
                        Button("Undo Spot") { vm.removeLastHealSpot() }
                            .disabled(vm.settings.blemish.manualSpots.isEmpty)
                        Button("Clear All", role: .destructive) { vm.clearAllHealSpots() }
                            .disabled(vm.settings.blemish.manualSpots.isEmpty)
                    }
                    .controlSize(.small)
                }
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
                    StudioSlider(title: "Lipstick Intensity", value: $vm.settings.makeup.lipIntensity, defaultValue: 0.35, accent: Color.pink, onStart: vm.pushUndoSnapshot)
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

                    StudioSlider(title: "Blush Intensity", value: $vm.settings.makeup.blushIntensity, defaultValue: 0.28, accent: Color.pink, onStart: vm.pushUndoSnapshot)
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
                    StudioSlider(title: "Teeth Whitening", value: $vm.settings.makeup.teethWhitening, defaultValue: 0.20, accent: Color.cyan, onStart: vm.pushUndoSnapshot)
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

            ToggleableSectionBox(
                title: "Tone Harmonization",
                isOn: $vm.settings.skinTone.harmonizationEnabled,
                onToggle: { enabled in
                    vm.pushUndoSnapshot()
                    let t = vm.settings.skinTone
                    if enabled && t.evenSkinTone < 0.01 && t.rosyGlow < 0.01 && t.tanBronze < 0.01 {
                        vm.settings.skinTone.evenSkinTone = 0.35
                    }
                }
            ) {
                VStack(spacing: 10) {
                    StudioSlider(title: "Even Skin Tone", value: $vm.settings.skinTone.evenSkinTone, defaultValue: 0.35, accent: Color.orange, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Rosy Healthy Glow", value: $vm.settings.skinTone.rosyGlow, defaultValue: 0.0, accent: Color.pink, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Golden Tan / Bronze", value: $vm.settings.skinTone.tanBronze, defaultValue: 0.0, accent: Color.brown, onStart: vm.pushUndoSnapshot)
                }
            }

            ToggleableSectionBox(
                title: "Skin Color Balance",
                isOn: $vm.settings.skinTone.colorBalanceEnabled,
                onToggle: { _ in vm.pushUndoSnapshot() }
            ) {
                VStack(spacing: 10) {
                    StudioSlider(title: "Warmth (Cool ↔ Warm)", value: $vm.settings.skinTone.warmth, range: -1...1, defaultValue: 0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Tint (Green ↔ Pink)", value: $vm.settings.skinTone.tint, range: -1...1, defaultValue: 0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Skin Brightness", value: $vm.settings.skinTone.brightness, range: -1...1, defaultValue: 0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Skin Contrast", value: $vm.settings.skinTone.contrast, range: -1...1, defaultValue: 0, onStart: vm.pushUndoSnapshot)
                    StudioSlider(title: "Skin Saturation", value: $vm.settings.skinTone.saturation, range: -1...1, defaultValue: 0, onStart: vm.pushUndoSnapshot)
                }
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
                                .foregroundStyle(Color.white)
                            Text(preset.category)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.white.opacity(0.08), in: Capsule())
                                .foregroundStyle(Color.secondary)
                        }
                        Text(preset.subtitle)
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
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
                .foregroundStyle(Color.white)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(Color.secondary)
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
                    .foregroundStyle(Color.secondary)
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
                .foregroundStyle(Color.secondary)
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
