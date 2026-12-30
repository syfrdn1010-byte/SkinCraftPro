import SwiftUI
import AppKit
import UniformTypeIdentifiers

private final class CanvasGestureState: ObservableObject {
    @Published var hoverPoint: CGPoint?
    @Published var isTargetedDrop: Bool = false
    var isDraggingStroke: Bool = false
    var lastNormStrokePoint: CGPoint?
    var dragStartPan: CGSize = .zero
    var isDraggingSplit: Bool = false
}

/// Interactive Metal-backed studio canvas supporting Drag & Drop import,
/// Pan & Zoom, Before/After Split Dragging, Live Brush Cursor, Manual Spot Healing,
/// Manual Skin Mask Painting, and Apple Vision Landmark Visualization.
public struct RetouchCanvasView: View {
    @ObservedObject var vm: RetouchEditorViewModel
    @StateObject private var gestureState = CanvasGestureState()

    public init(vm: RetouchEditorViewModel) {
        self.vm = vm
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                // Dark neutral studio backdrop (standard 18% dark charcoal for accurate skin tone evaluation)
                Color(red: 0.11, green: 0.115, blue: 0.125)
                    .ignoresSafeArea()

                if let image = vm.previewNSImage {
                    let displayRect = fittedRect(imageSize: image.size, in: geo.size)

                    ZStack {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: displayRect.width, height: displayRect.height)
                            .shadow(color: .black.opacity(0.55), radius: 22, x: 0, y: 10)

                        // Optional Apple Vision 76-point Face Landmarks overlay
                        if vm.showFaceLandmarks, let analysis = vm.faceAnalysis {
                            FaceLandmarksOverlay(analysis: analysis, size: displayRect.size)
                                .frame(width: displayRect.width, height: displayRect.height)
                                .allowsHitTesting(false)
                        }

                        // Manual Acne Heal Spot markers (visible when Spot Heal tool active)
                        if vm.activeTool == .spotHeal {
                            HealSpotsOverlay(
                                spots: vm.settings.blemish.manualSpots,
                                size: displayRect.size
                            )
                            .frame(width: displayRect.width, height: displayRect.height)
                            .allowsHitTesting(false)
                        }

                        // Split Before/After interactive handle & badges
                        if vm.compareMode == .splitVertical {
                            SplitCompareOverlay(
                                splitPosition: $vm.splitPosition,
                                size: displayRect.size
                            )
                            .frame(width: displayRect.width, height: displayRect.height)
                        }
                    }
                    .position(x: displayRect.midX, y: displayRect.midY)
                    .gesture(makeCanvasGesture(displayRect: displayRect))
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                vm.zoomScale = max(0.35, min(6.0, value))
                            }
                    )

                    // Live brush cursor circle matching exact GPU radius
                    if let pt = gestureState.hoverPoint, vm.activeTool != .inspect {
                        let minDim = min(displayRect.width, displayRect.height)
                        let cursorDia = max(8, CGFloat(vm.brushRadiusNorm) * minDim * 2.0)
                        Circle()
                            .stroke(brushCursorColor, lineWidth: 1.5)
                            .background(Circle().fill(brushCursorColor.opacity(0.12)))
                            .frame(width: cursorDia, height: cursorDia)
                            .position(pt)
                            .allowsHitTesting(false)
                    }

                    // Top floating indicator badges
                    VStack {
                        HStack {
                            if vm.isAnalyzingFace {
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Analyzing face & skin on Apple Neural Engine…")
                                        .font(.caption.weight(.medium))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.ultraThinMaterial, in: Capsule())
                            }
                            if vm.settings.skinMask.showMaskOverlay {
                                Label("Skin Mask Overlay Active", systemImage: "eye.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.pink.opacity(0.85), in: Capsule())
                            }
                            Spacer()
                            if vm.compareMode == .beforeOnly {
                                Text("ORIGINAL")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.black.opacity(0.7), in: Capsule())
                            }
                        }
                        .padding(14)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                } else {
                    emptyDropState
                }
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let pt):
                    gestureState.hoverPoint = pt
                case .ended:
                    gestureState.hoverPoint = nil
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8]))
                    .padding(10)
                    .opacity(gestureState.isTargetedDrop ? 1 : 0)
            )
            .onDrop(of: [.fileURL], isTargeted: $gestureState.isTargetedDrop) { providers in
                handleDrop(providers: providers)
            }
        }
    }

    // MARK: - Empty Drop Placeholder

    private var emptyDropState: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.pink.opacity(0.28), Color.orange.opacity(0.22)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 92, height: 92)
                Image(systemName: "person.crop.rectangle.badge.plus")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(Color.white.opacity(0.92))
            }

            VStack(spacing: 6) {
                Text("SkinCraft Pro for Apple Silicon")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                Text("Drop a portrait photo (RAW, JPEG, PNG, HEIC, TIFF) here to auto-select facial skin, clear acne, refine texture, and enhance makeup.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }

            HStack(spacing: 12) {
                Button {
                    vm.openPhotoPanel()
                } label: {
                    Label("Open Portrait Photo", systemImage: "folder.badge.plus")
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    vm.showBatchSheet = true
                } label: {
                    Label("Batch Retouch Folder", systemImage: "square.stack.3d.up")
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            HStack(spacing: 18) {
                featureChip(icon: "cpu", text: "Apple Neural Engine Face Mask")
                featureChip(icon: "bolt.fill", text: "Metal 16-bit Frequency Separation")
                featureChip(icon: "sparkles", text: "Auto Acne & Makeup")
            }
            .padding(.top, 8)
        }
        .padding(32)
    }

    private func featureChip(icon: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.pink)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.05), in: Capsule())
    }

    // MARK: - Coordinate Mapping & Gestures

    private var brushCursorColor: Color {
        switch vm.activeTool {
        case .spotHeal: return .yellow
        case .maskAdd: return .pink
        case .maskErase: return .cyan
        case .inspect: return .white
        }
    }

    private func fittedRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let padding: CGFloat = 24
        let availW = max(1, containerSize.width - padding * 2)
        let availH = max(1, containerSize.height - padding * 2)
        let fitScale = min(availW / imageSize.width, availH / imageSize.height)
        let w = imageSize.width * fitScale * vm.zoomScale
        let h = imageSize.height * fitScale * vm.zoomScale
        let x = (containerSize.width - w) * 0.5 + vm.panOffset.width
        let y = (containerSize.height - h) * 0.5 + vm.panOffset.height
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func makeCanvasGesture(displayRect: CGRect) -> some Gesture {
        let state = gestureState
        return DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                // Local coordinate inside the displayRect ZStack -> normalize to [0, 1]
                let localPt = value.location
                let norm = CGPoint(
                    x: max(0, min(1, localPt.x / max(1, displayRect.width))),
                    y: max(0, min(1, localPt.y / max(1, displayRect.height)))
                )

                // Check if user grabbed the vertical split line in Compare mode
                if vm.compareMode == .splitVertical && !state.isDraggingStroke {
                    let splitX = CGFloat(vm.splitPosition) * displayRect.width
                    if state.isDraggingSplit || abs(value.startLocation.x - splitX) < 18 {
                        state.isDraggingSplit = true
                        vm.splitPosition = Float(norm.x)
                        return
                    }
                }

                switch vm.activeTool {
                case .inspect:
                    if !state.isDraggingStroke {
                        state.isDraggingStroke = true
                        state.dragStartPan = vm.panOffset
                    }
                    vm.panOffset = CGSize(
                        width: state.dragStartPan.width + value.translation.width,
                        height: state.dragStartPan.height + value.translation.height
                    )

                case .maskAdd, .maskErase:
                    if !state.isDraggingStroke {
                        state.isDraggingStroke = true
                        vm.beginStrokeHistoryCheckpoint()
                        state.lastNormStrokePoint = norm
                    }
                    let prev = state.lastNormStrokePoint ?? norm
                    vm.applyManualMaskStroke(from: prev, to: norm, isAdding: vm.activeTool == .maskAdd)
                    state.lastNormStrokePoint = norm

                case .spotHeal:
                    // Add spot on initial click/tap (or spaced drag strokes)
                    if !state.isDraggingStroke {
                        state.isDraggingStroke = true
                        vm.addManualHealSpot(at: norm)
                        state.lastNormStrokePoint = norm
                    } else if let prev = state.lastNormStrokePoint {
                        let dist = hypot(norm.x - prev.x, norm.y - prev.y)
                        if dist > CGFloat(vm.brushRadiusNorm) * 0.85 {
                            vm.addManualHealSpot(at: norm)
                            state.lastNormStrokePoint = norm
                        }
                    }
                }
            }
            .onEnded { _ in
                state.isDraggingStroke = false
                state.isDraggingSplit = false
                state.lastNormStrokePoint = nil
            }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let first = providers.first else { return false }
        let viewModel = vm
        first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
            Task { @MainActor in
                viewModel.loadImage(from: url)
            }
        }
        return true
    }
}

// MARK: - Split Vertical Compare Divider

private struct SplitCompareOverlay: View {
    @Binding var splitPosition: Float
    let size: CGSize

    var body: some View {
        let x = CGFloat(splitPosition) * size.width
        ZStack(alignment: .topLeading) {
            // Labels
            HStack {
                Text("BEFORE")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.65), in: Capsule())
                Spacer()
                Text("AFTER")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.pink.opacity(0.8), in: Capsule())
            }
            .padding(10)

            // Center drag knob on split line
            Circle()
                .fill(Color.white)
                .frame(width: 28, height: 28)
                .overlay(
                    Image(systemName: "arrow.left.and.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.black)
                )
                .shadow(radius: 4)
                .position(x: x, y: size.height * 0.5)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Face Landmarks Visualization Overlay

private struct FaceLandmarksOverlay: View {
    let analysis: FaceAnalysisResult
    let size: CGSize

    var body: some View {
        Canvas { ctx, _ in
            for face in analysis.faces {
                drawPolygon(face.fullFaceOval.points, in: ctx, color: Color.cyan.opacity(0.75), lineWidth: 1.4, closed: true)
                drawPolygon(face.leftEye.points, in: ctx, color: Color.yellow.opacity(0.85), lineWidth: 1.2, closed: true)
                drawPolygon(face.rightEye.points, in: ctx, color: Color.yellow.opacity(0.85), lineWidth: 1.2, closed: true)
                drawPolygon(face.leftEyebrow.points, in: ctx, color: Color.orange.opacity(0.75), lineWidth: 1.1, closed: false)
                drawPolygon(face.rightEyebrow.points, in: ctx, color: Color.orange.opacity(0.75), lineWidth: 1.1, closed: false)
                drawPolygon(face.outerLips.points, in: ctx, color: Color.pink.opacity(0.9), lineWidth: 1.4, closed: true)
                drawPolygon(face.noseCrest.points, in: ctx, color: Color.mint.opacity(0.75), lineWidth: 1.2, closed: false)
            }
        }
    }

    private func drawPolygon(_ pts: [CGPoint], in ctx: GraphicsContext, color: Color, lineWidth: CGFloat, closed: Bool) {
        guard pts.count >= 2 else { return }
        var path = Path()
        path.move(to: CGPoint(x: pts[0].x * size.width, y: pts[0].y * size.height))
        for p in pts.dropFirst() {
            path.addLine(to: CGPoint(x: p.x * size.width, y: p.y * size.height))
        }
        if closed { path.closeSubpath() }
        ctx.stroke(path, with: .color(color), lineWidth: lineWidth)
    }
}

// MARK: - Manual Spot Healing Marker Overlay

private struct HealSpotsOverlay: View {
    let spots: [HealSpot]
    let size: CGSize

    var body: some View {
        let minDim = min(size.width, size.height)
        Canvas { ctx, _ in
            for spot in spots {
                let cx = CGFloat(spot.centerX) * size.width
                let cy = CGFloat(spot.centerY) * size.height
                let r = max(4, CGFloat(spot.radius) * minDim)
                let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                ctx.stroke(Path(ellipseIn: rect), with: .color(Color.yellow.opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
        }
    }
}
