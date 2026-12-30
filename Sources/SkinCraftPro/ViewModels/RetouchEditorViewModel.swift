import Foundation
import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

public enum InspectorTab: String, CaseIterable, Identifiable {
    case aiBeauty = "AI Beauty"
    case skinMask = "Skin Mask"
    case smooth = "Smooth"
    case acne = "Acne"
    case makeup = "Makeup"
    case tone = "Tone"
    case presets = "Presets"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .aiBeauty: return "brain.head.profile"
        case .skinMask: return "face.smiling"
        case .smooth: return "sparkles"
        case .acne: return "bandage.fill"
        case .makeup: return "wand.and.stars"
        case .tone: return "sun.max.fill"
        case .presets: return "square.grid.2x2.fill"
        }
    }
}

private struct EditorSnapshot {
    let settings: RetouchSettings
    let manualMask: (data: Data, width: Int, height: Int)?
}

@MainActor
public final class RetouchEditorViewModel: ObservableObject {
    // MARK: - Core Services
    public let faceEngine = FaceDetectionEngine()
    public let aiBeautyEngine = AIBeautyEngine()
    public private(set) var renderer: MetalRetouchRenderer?

    // MARK: - Document & Image State
    @Published public var sourceURL: URL?
    @Published public var originalCGImage: CGImage?
    @Published public var previewNSImage: NSImage?
    @Published public var faceAnalysis: FaceAnalysisResult?
    @Published public var aiDiagnostics: AIBeautyDiagnostics = .empty
    @Published public var isAnalyzingFace: Bool = false
    @Published public var statusMessage: String = "Drop a portrait or click Open Photo to begin"
    @Published public var gpuStatusBadge: String = "Apple Silicon Metal"
    @Published public var renderTimeMs: Double = 0
    @Published public var errorMessage: String?

    // MARK: - Retouch Parameters & Presets
    @Published public var settings: RetouchSettings = RetouchSettings() {
        didSet {
            if oldValue.makeup.blushStyle != settings.makeup.blushStyle {
                regenerateBlushMask()
            }
            scheduleRender()
        }
    }
    @Published public var presets: [RetouchPreset] = RetouchPreset.builtInPresets
    @Published public var activePresetID: UUID?

    // MARK: - Editor Tool & Viewport State
    @Published public var activeTab: InspectorTab = .aiBeauty
    @Published public var activeTool: EditorTool = .inspect
    @Published public var compareMode: CompareMode = .edited {
        didSet { scheduleRender() }
    }
    @Published public var splitPosition: Float = 0.5 {
        didSet { scheduleRender() }
    }
    @Published public var showFaceLandmarks: Bool = false
    @Published public var zoomScale: CGFloat = 1.0
    @Published public var panOffset: CGSize = .zero

    // Brush configuration
    @Published public var brushRadiusNorm: Float = 0.024     // Relative to image min dimension
    @Published public var brushHardness: Float = 0.45
    @Published public var brushOpacity: Float = 0.85
    @Published public var healSpotStrength: Float = 0.92

    // Batch Export State
    @Published public var showExportSheet: Bool = false
    @Published public var showBatchSheet: Bool = false
    @Published public var exportOptions = ExportOptions()
    @Published public var isExporting: Bool = false
    @Published public var batchProgressText: String = ""
    @Published public var batchProgressFraction: Double = 0

    // MARK: - Undo / Redo Stack
    private var undoStack: [EditorSnapshot] = []
    private var redoStack: [EditorSnapshot] = []
    @Published public private(set) var canUndo: Bool = false
    @Published public private(set) var canRedo: Bool = false

    private var renderTask: Task<Void, Never>?
    private let customPresetsKey = "SkinCraftPro.CustomPresets.v1"

    public init() {
        loadCustomPresets()
        do {
            let r = try MetalRetouchRenderer()
            self.renderer = r
            self.gpuStatusBadge = "\(r.gpuName)\(r.supportsUnifiedMemory ? " • Unified Memory" : "")"
        } catch {
            self.errorMessage = error.localizedDescription
            self.gpuStatusBadge = "Metal Unavailable"
        }
    }

    // MARK: - Opening Images

    public func openPhotoPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Portrait Photo"
        panel.allowedContentTypes = [.jpeg, .png, .tiff, .heic, .rawImage, .image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            loadImage(from: url)
        }
    }

    public func loadImage(from url: URL) {
        do {
            let cgImage = try ImageIOAndBatchService.loadOrientedCGImage(from: url)
            self.sourceURL = url
            loadCGImage(cgImage, title: url.lastPathComponent)
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    public func loadCGImage(_ cgImage: CGImage, title: String) {
        guard let renderer else {
            errorMessage = "Metal GPU renderer is not initialized."
            return
        }

        do {
            self.originalCGImage = cgImage
            self.zoomScale = 1.0
            self.panOffset = .zero
            self.undoStack.removeAll()
            self.redoStack.removeAll()
            updateUndoFlags()

            try renderer.loadWorkingImage(cgImage, maxPreviewDimension: 2048)

            // Reset per-image manual spots while keeping current preset/sliders
            var fresh = settings
            fresh.blemish.manualSpots = []
            self.settings = fresh

            statusMessage = "Loaded \(title) (\(cgImage.width)×\(cgImage.height)) — Detecting face & skin…"
            runAutoFaceAndSkinDetection()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    // MARK: - Apple Vision Auto Face & Skin Detection

    public func runAutoFaceAndSkinDetection() {
        guard let cgImage = originalCGImage, let renderer else { return }
        isAnalyzingFace = true

        Task {
            do {
                let analysis = try await faceEngine.analyze(image: cgImage, blushStyle: settings.makeup.blushStyle)
                let diagnostics = aiBeautyEngine.diagnose(image: cgImage, analysis: analysis)
                self.faceAnalysis = analysis
                self.aiDiagnostics = diagnostics
                try renderer.uploadFaceAnalysisMasks(analysis)
                self.isAnalyzingFace = false

                let faceCount = analysis.faces.count
                let ms = String(format: "%.0f", analysis.analysisTimeMs)
                let clothNote = analysis.skinProfile.hasClothingSample ? " + Anti-Clothing" : ""
                let poseNote = analysis.hasBodyPose ? " + Body Pose" : ""
                if faceCount > 0 {
                    statusMessage = "Detected \(faceCount) face\(faceCount > 1 ? "s" : "")\(poseNote)\(clothNote) • AI Skin Score: \(diagnostics.skinQualityScore)/100 (\(ms) ms)"
                } else {
                    statusMessage = "No frontal face detected — using person-silhouette skin isolation (\(ms) ms)"
                }
                renderImmediately()
            } catch {
                self.isAnalyzingFace = false
                self.errorMessage = "Face analysis failed: \(error.localizedDescription)"
                renderImmediately()
            }
        }
    }

    /// 1-Click AI Beauty: applies portrait-adaptive retouch, acne repair, makeup, sculpt & studio relight.
    public func runAIBeautyAuto(style: AIBeautyStyle? = nil, strength: Float? = nil) {
        guard originalCGImage != nil else { return }
        pushUndoSnapshot()
        let chosenStyle = style ?? settings.aiBeauty.style
        let chosenStrength = strength ?? settings.aiBeauty.masterStrength
        let updated = aiBeautyEngine.applyAIBeauty(
            to: settings,
            diagnostics: aiDiagnostics,
            style: chosenStyle,
            strength: chosenStrength
        )
        self.settings = updated
        self.activePresetID = nil
        statusMessage = "AI Beauty (\(chosenStyle.rawValue) • \(Int(chosenStrength * 100))%) diterapkan — Skin Score \(aiDiagnostics.skinQualityScore)/100"
    }

    public func applyQuickAISkinTone(preset: String) {
        pushUndoSnapshot()
        settings.skinTone.harmonizationEnabled = true
        settings.skinTone.colorBalanceEnabled = true
        switch preset {
        case "Natural":
            settings.skinTone.evenSkinTone = 0.36
            settings.skinTone.brightness = 0.02
            settings.skinTone.warmth = 0.0
            settings.skinTone.rosyGlow = 0.10
            settings.skinTone.tanBronze = 0.0
        case "Fair Bright":
            settings.skinTone.evenSkinTone = 0.50
            settings.skinTone.brightness = 0.14
            settings.skinTone.warmth = -0.06
            settings.skinTone.rosyGlow = 0.12
            settings.skinTone.tanBronze = 0.0
        case "Rosy Glow":
            settings.skinTone.evenSkinTone = 0.42
            settings.skinTone.brightness = 0.06
            settings.skinTone.warmth = 0.04
            settings.skinTone.rosyGlow = 0.34
            settings.skinTone.tanBronze = 0.0
        case "Golden Tan":
            settings.skinTone.evenSkinTone = 0.44
            settings.skinTone.brightness = 0.0
            settings.skinTone.warmth = 0.18
            settings.skinTone.rosyGlow = 0.06
            settings.skinTone.tanBronze = 0.32
        default:
            break
        }
        statusMessage = "AI Skin Tone preset diterapkan: \(preset)"
    }

    private func regenerateBlushMask() {
        guard let analysis = faceAnalysis,
              let cgImage = originalCGImage,
              let renderer else { return }
        if let updated = faceEngine.regenerateMakeupZoneMask(
            faces: analysis.faces,
            imageSize: CGSize(width: cgImage.width, height: cgImage.height),
            blushStyle: settings.makeup.blushStyle
        ) {
            faceAnalysis?.makeupZoneMaskImage = updated
            try? renderer.updateMakeupZoneMask(updated)
        }
    }

    // MARK: - Real-Time Metal Render Scheduling

    public func scheduleRender() {
        guard originalCGImage != nil else { return }
        renderTask?.cancel()
        renderTask = Task { @MainActor [weak self] in
            // Coalesce rapid slider drags to ~60Hz
            try? await Task.sleep(nanoseconds: 12_000_000)
            guard !Task.isCancelled else { return }
            self?.renderImmediately()
        }
    }

    public func renderImmediately() {
        guard originalCGImage != nil, let renderer else { return }
        let t0 = CFAbsoluteTimeGetCurrent()
        do {
            let outCG = try renderer.renderPreview(
                settings: settings,
                skinProfile: faceAnalysis?.skinProfile ?? .universalFallback,
                faces: faceAnalysis?.faces ?? [],
                hasFace: faceAnalysis?.hasFaces ?? false,
                compareMode: compareMode,
                splitPosition: splitPosition
            )
            self.previewNSImage = NSImage(cgImage: outCG, size: NSSize(width: outCG.width, height: outCG.height))
            self.renderTimeMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    // MARK: - Brush & Spot Healing Interactions

    public func beginStrokeHistoryCheckpoint() {
        pushUndoSnapshot()
    }

    public func applyManualMaskStroke(from prevNorm: CGPoint, to norm: CGPoint, isAdding: Bool) {
        guard let renderer else { return }
        renderer.paintManualMask(
            from: prevNorm,
            to: norm,
            radius: brushRadiusNorm,
            hardness: brushHardness,
            opacity: brushOpacity,
            mode: isAdding ? 1 : -1
        )
        renderImmediately()
    }

    public func addManualHealSpot(at normPoint: CGPoint) {
        pushUndoSnapshot()
        let spot = HealSpot(
            centerX: Float(normPoint.x),
            centerY: Float(normPoint.y),
            radius: brushRadiusNorm,
            strength: healSpotStrength
        )
        settings.blemish.manualSpots.append(spot)
        statusMessage = "Healed blemish spot #\(settings.blemish.manualSpots.count)"
    }

    public func removeLastHealSpot() {
        guard !settings.blemish.manualSpots.isEmpty else { return }
        pushUndoSnapshot()
        settings.blemish.manualSpots.removeLast()
    }

    public func clearAllHealSpots() {
        guard !settings.blemish.manualSpots.isEmpty else { return }
        pushUndoSnapshot()
        settings.blemish.manualSpots.removeAll()
    }

    public func resetManualSkinMask() {
        pushUndoSnapshot()
        renderer?.resetManualMask()
        renderImmediately()
        statusMessage = "Reset manual skin mask brush strokes"
    }

    // MARK: - Presets & Reset

    public func applyPreset(_ preset: RetouchPreset) {
        pushUndoSnapshot()
        let existingSpots = settings.blemish.manualSpots
        let existingMask = settings.skinMask
        var next = preset.settings
        next.blemish.manualSpots = existingSpots
        next.skinMask = existingMask
        self.settings = next
        self.activePresetID = preset.id
        statusMessage = "Applied preset: \(preset.name)"
    }

    public func saveCurrentAsCustomPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var copy = settings
        copy.blemish.manualSpots = []
        copy.skinMask.showMaskOverlay = false

        let custom = RetouchPreset(
            name: trimmed,
            subtitle: "Custom Studio Preset",
            category: "Custom",
            isBuiltIn: false,
            settings: copy
        )
        presets.insert(custom, at: 0)
        activePresetID = custom.id
        persistCustomPresets()
        statusMessage = "Saved custom preset '\(trimmed)'"
    }

    public func deleteCustomPreset(_ preset: RetouchPreset) {
        guard !preset.isBuiltIn else { return }
        presets.removeAll { $0.id == preset.id }
        persistCustomPresets()
    }

    public func resetAllAdjustments() {
        pushUndoSnapshot()
        self.settings = .clean
        self.activePresetID = nil
        renderer?.resetManualMask()
        statusMessage = "Reset all adjustments to original"
    }

    // MARK: - Undo / Redo

    public func pushUndoSnapshot() {
        let snap = EditorSnapshot(settings: settings, manualMask: renderer?.snapshotManualMask())
        undoStack.append(snap)
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack.removeAll()
        updateUndoFlags()
    }

    public func undo() {
        guard let prev = undoStack.popLast() else { return }
        let current = EditorSnapshot(settings: settings, manualMask: renderer?.snapshotManualMask())
        redoStack.append(current)
        if let mask = prev.manualMask {
            renderer?.restoreManualMask(data: mask.data, width: mask.width, height: mask.height)
        }
        self.settings = prev.settings
        updateUndoFlags()
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        let current = EditorSnapshot(settings: settings, manualMask: renderer?.snapshotManualMask())
        undoStack.append(current)
        if let mask = next.manualMask {
            renderer?.restoreManualMask(data: mask.data, width: mask.width, height: mask.height)
        }
        self.settings = next.settings
        updateUndoFlags()
    }

    private func updateUndoFlags() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    // MARK: - Single & Batch Export

    public func exportCurrentPhoto() {
        guard let original = originalCGImage, let renderer else { return }

        let panel = NSSavePanel()
        panel.title = "Export Retouched Portrait"
        panel.allowedContentTypes = [exportOptions.format.utType]
        let baseName = sourceURL?.deletingPathExtension().lastPathComponent ?? "portrait"
        panel.nameFieldStringValue = "\(baseName)\(exportOptions.filenameSuffix).\(exportOptions.format.fileExtension)"

        guard panel.runModal() == .OK, let outURL = panel.url else { return }

        isExporting = true
        let currentSettings = settings
        let currentAnalysis = faceAnalysis
        let maskSnap = renderer.snapshotManualMask()
        let opts = exportOptions

        Task.detached(priority: .userInitiated) {
            do {
                let fullCG = try renderer.renderFullResolutionExport(
                    sourceImage: original,
                    analysis: currentAnalysis,
                    settings: currentSettings,
                    manualMaskSnapshot: maskSnap
                )
                try ImageIOAndBatchService.save(cgImage: fullCG, to: outURL, options: opts)
                await MainActor.run {
                    self.isExporting = false
                    self.showExportSheet = false
                    self.statusMessage = "Exported full resolution (\(fullCG.width)×\(fullCG.height)) to \(outURL.lastPathComponent)"
                }
            } catch {
                await MainActor.run {
                    self.isExporting = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func runBatchProcess(inputURLs: [URL], outputDirectory: URL) {
        guard let renderer, !inputURLs.isEmpty else { return }
        isExporting = true
        batchProgressFraction = 0
        batchProgressText = "Preparing batch..."

        let currentSettings = settings
        let opts = exportOptions

        Task {
            do {
                let count = try await ImageIOAndBatchService.runBatchRetouch(
                    inputURLs: inputURLs,
                    outputDirectory: outputDirectory,
                    settings: currentSettings,
                    exportOptions: opts,
                    faceEngine: faceEngine,
                    renderer: renderer
                ) { done, total, filename in
                    self.batchProgressFraction = total > 0 ? Double(done) / Double(total) : 1.0
                    self.batchProgressText = done < total ? "Processing \(done + 1)/\(total): \(filename)" : "Completed \(total) photos"
                }
                self.isExporting = false
                self.statusMessage = "Batch retouched \(count) portraits into \(outputDirectory.lastPathComponent)"
            } catch {
                self.isExporting = false
                self.errorMessage = "Batch error: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Persistence Helpers

    private func loadCustomPresets() {
        guard let data = UserDefaults.standard.data(forKey: customPresetsKey),
              let saved = try? JSONDecoder().decode([RetouchPreset].self, from: data) else {
            return
        }
        presets = saved + RetouchPreset.builtInPresets
    }

    private func persistCustomPresets() {
        let customOnly = presets.filter { !$0.isBuiltIn }
        if let data = try? JSONEncoder().encode(customOnly) {
            UserDefaults.standard.set(data, forKey: customPresetsKey)
        }
    }
}
