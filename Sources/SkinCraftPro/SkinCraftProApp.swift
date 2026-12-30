import SwiftUI
import AppKit

@MainActor
@main
public struct SkinCraftProApp: App {
    @StateObject private var viewModel = RetouchEditorViewModel()

    public init() {}

    public var body: some Scene {
        WindowGroup("SkinCraft Pro — Apple Silicon Retouching Studio") {
            ContentView(vm: viewModel)
                .frame(minWidth: 1120, minHeight: 720)
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Portrait Photo…") {
                    viewModel.openPhotoPanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Export Full Resolution…") {
                    viewModel.showExportSheet = true
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(viewModel.originalCGImage == nil)

                Button("Batch Retouch Portraits…") {
                    viewModel.showBatchSheet = true
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            }

            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { viewModel.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!viewModel.canUndo)

                Button("Redo") { viewModel.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!viewModel.canRedo)
            }

            CommandMenu("Retouch Tools") {
                Button("View / Pan Tool") { viewModel.activeTool = .inspect }
                    .keyboardShortcut("v", modifiers: [])

                Button("Acne Spot Healing Brush") { viewModel.activeTool = .spotHeal }
                    .keyboardShortcut("j", modifiers: [])

                Button("Add Skin Mask Brush (+)") {
                    viewModel.activeTool = .maskAdd
                    viewModel.settings.skinMask.showMaskOverlay = true
                }
                .keyboardShortcut("b", modifiers: [])

                Button("Erase Skin Mask Brush (-)") {
                    viewModel.activeTool = .maskErase
                    viewModel.settings.skinMask.showMaskOverlay = true
                }
                .keyboardShortcut("e", modifiers: [])

                Divider()

                Button("Decrease Brush Size") {
                    viewModel.brushRadiusNorm = max(0.005, viewModel.brushRadiusNorm - 0.004)
                }
                .keyboardShortcut("[", modifiers: [])

                Button("Increase Brush Size") {
                    viewModel.brushRadiusNorm = min(0.09, viewModel.brushRadiusNorm + 0.004)
                }
                .keyboardShortcut("]", modifiers: [])

                Divider()

                Button("Toggle Skin Mask Overlay") {
                    viewModel.settings.skinMask.showMaskOverlay.toggle()
                }
                .keyboardShortcut("m", modifiers: [])

                Button("Toggle Before / After Split") {
                    viewModel.compareMode = (viewModel.compareMode == .splitVertical) ? .edited : .splitVertical
                }
                .keyboardShortcut("\\", modifiers: [])

                Button("Re-Run Auto Face & Skin Detection") {
                    viewModel.runAutoFaceAndSkinDetection()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(viewModel.originalCGImage == nil)
            }
        }
    }
}
