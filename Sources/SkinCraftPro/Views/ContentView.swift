import SwiftUI

public struct ContentView: View {
    @ObservedObject var vm: RetouchEditorViewModel

    public init(vm: RetouchEditorViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Top Studio Toolbar
            topToolbar
                .zIndex(10)
            Divider()

            // Main 3-Column Studio Workspace
            HStack(spacing: 0) {
                leftToolRail
                    .zIndex(5)
                Divider()
                RetouchCanvasView(vm: vm)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .zIndex(0)
                Divider()
                InspectorPanelsView(vm: vm)
                    .frame(width: 332)
                    .zIndex(5)
            }
            .clipped()

            Divider()
            // Bottom Telemetry & Zoom Status Bar
            bottomStatusBar
                .zIndex(10)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $vm.showExportSheet) {
            ExportSheetView(vm: vm)
        }
        .sheet(isPresented: $vm.showBatchSheet) {
            BatchExportSheetView(vm: vm)
        }
        .alert("SkinCraft Pro", isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }

    // MARK: - Top Studio Toolbar

    private var topToolbar: some View {
        HStack(spacing: 12) {
            // Brand + Open
            HStack(spacing: 8) {
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(
                        LinearGradient(colors: [.pink, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                Text("SkinCraft Pro")
                    .font(.headline.weight(.semibold))
            }

            Button {
                vm.openPhotoPanel()
            } label: {
                Label("Open", systemImage: "folder")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                vm.runAutoFaceAndSkinDetection()
            } label: {
                Label("Auto Skin", systemImage: "faceid")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(vm.originalCGImage == nil || vm.isAnalyzingFace)

            Button {
                vm.activeTab = .aiBeauty
                vm.runAIBeautyAuto()
            } label: {
                Label("AI Beauty", systemImage: "wand.and.stars")
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.purple)
            .controlSize(.small)
            .disabled(vm.originalCGImage == nil || vm.isAnalyzingFace)
            .help("Analisis wajah & terapkan AI Auto Beauty sekali klik")

            Spacer()

            // Before / Split / Edited Compare Mode
            Picker("Compare", selection: $vm.compareMode) {
                ForEach(CompareMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 210)
            .disabled(vm.originalCGImage == nil)

            Spacer()

            // Undo / Redo / Reset
            HStack(spacing: 4) {
                Button { vm.undo() } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .disabled(!vm.canUndo)
                .help("Undo (⌘Z)")

                Button { vm.redo() } label: {
                    Image(systemName: "arrow.uturn.forward")
                }
                .disabled(!vm.canRedo)
                .help("Redo (⇧⌘Z)")

                Button { vm.resetAllAdjustments() } label: {
                    Label("Reset", systemImage: "arrow.counterclockwise")
                }
                .disabled(vm.originalCGImage == nil)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                vm.showBatchSheet = true
            } label: {
                Label("Batch", systemImage: "square.stack.3d.up")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                vm.showExportSheet = true
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)
            .tint(.pink)
            .controlSize(.small)
            .disabled(vm.originalCGImage == nil)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(red: 0.14, green: 0.145, blue: 0.16))
    }

    // MARK: - Left Slim Tool Rail

    private var leftToolRail: some View {
        VStack(spacing: 8) {
            ForEach(EditorTool.allCases) { tool in
                Button {
                    vm.activeTool = tool
                    if tool == .maskAdd || tool == .maskErase {
                        vm.settings.skinMask.showMaskOverlay = true
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tool.systemImage)
                            .font(.system(size: 16))
                        Text(tool.rawValue)
                            .font(.system(size: 9, weight: .medium))
                    }
                    .frame(width: 48, height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(vm.activeTool == tool ? Color.pink.opacity(0.28) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(vm.activeTool == tool ? Color.pink : Color.clear, lineWidth: 1)
                    )
                    .foregroundStyle(vm.activeTool == tool ? Color.white : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(tool.tooltip)
            }

            Divider().frame(width: 32).padding(.vertical, 4)

            // Quick Skin Mask Rubylith Toggle
            Button {
                vm.settings.skinMask.showMaskOverlay.toggle()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: vm.settings.skinMask.showMaskOverlay ? "eye.fill" : "eye")
                        .font(.system(size: 15))
                    Text("Mask")
                        .font(.system(size: 9))
                }
                .frame(width: 48, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(vm.settings.skinMask.showMaskOverlay ? Color.pink.opacity(0.25) : Color.clear)
                )
                .foregroundStyle(vm.settings.skinMask.showMaskOverlay ? Color.pink : Color.secondary)
            }
            .buttonStyle(.plain)
            .help("Toggle Skin Mask Overlay (M)")

            // Face Landmarks Toggle
            Button {
                vm.showFaceLandmarks.toggle()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 15))
                    Text("Mesh")
                        .font(.system(size: 9))
                }
                .frame(width: 48, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(vm.showFaceLandmarks ? Color.cyan.opacity(0.22) : Color.clear)
                )
                .foregroundStyle(vm.showFaceLandmarks ? Color.cyan : Color.secondary)
            }
            .buttonStyle(.plain)
            .help("Show Apple Vision 76-Point Face Landmarks")

            Spacer()
        }
        .padding(.vertical, 10)
        .frame(width: 60)
        .background(Color(red: 0.13, green: 0.135, blue: 0.15))
    }

    // MARK: - Bottom Telemetry & Zoom Status Bar

    private var bottomStatusBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Circle()
                    .fill(vm.renderer != nil ? Color.green : Color.red)
                    .frame(width: 7, height: 7)
                Text(vm.gpuStatusBadge)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            if vm.renderTimeMs > 0 {
                Text(String(format: "GPU Pass: %.1f ms", vm.renderTimeMs))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Divider().frame(height: 12)

            Text(vm.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer()

            // Zoom Controls
            HStack(spacing: 6) {
                Button {
                    vm.zoomScale = max(0.25, vm.zoomScale - 0.25)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .buttonStyle(.borderless)

                Text("\(Int(vm.zoomScale * 100))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 44)

                Button {
                    vm.zoomScale = min(8.0, vm.zoomScale + 0.25)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .buttonStyle(.borderless)

                Button("Fit") {
                    vm.zoomScale = 1.0
                    vm.panOffset = .zero
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color(red: 0.12, green: 0.125, blue: 0.14))
    }
}
