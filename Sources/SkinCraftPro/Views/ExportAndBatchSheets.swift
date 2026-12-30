import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct ExportSheetView: View {
    @ObservedObject var vm: RetouchEditorViewModel
    @Environment(\.dismiss) private var dismiss

    public init(vm: RetouchEditorViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export Full-Resolution Portrait")
                .font(.title3.weight(.semibold))

            if let img = vm.originalCGImage {
                Text("Output Dimensions: \(img.width) × \(img.height) px • Rendered on \(vm.gpuStatusBadge)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Form {
                Picker("File Format", selection: $vm.exportOptions.format) {
                    ForEach(ExportFormat.allCases) { fmt in
                        Text(fmt.rawValue).tag(fmt)
                    }
                }
                if vm.exportOptions.format == .jpeg || vm.exportOptions.format == .heic {
                    HStack {
                        Text("Quality")
                        Slider(value: $vm.exportOptions.jpegQuality, in: 0.6...1.0)
                        Text("\(Int(vm.exportOptions.jpegQuality * 100))%")
                            .monospacedDigit()
                            .frame(width: 42, alignment: .trailing)
                    }
                }
                TextField("Filename Suffix", text: $vm.exportOptions.filenameSuffix)
            }
            .formStyle(.grouped)

            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if vm.isExporting {
                    ProgressView().controlSize(.small)
                }
                Button("Choose Destination & Export…") {
                    vm.exportCurrentPhoto()
                }
                .buttonStyle(.borderedProminent)
                .tint(.pink)
                .disabled(vm.isExporting || vm.originalCGImage == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

private final class BatchSelectionState: ObservableObject {
    @Published var selectedInputURLs: [URL] = []
    @Published var outputFolderURL: URL?
}

public struct BatchExportSheetView: View {
    @ObservedObject var vm: RetouchEditorViewModel
    @Environment(\.dismiss) private var dismiss

    @StateObject private var selection = BatchSelectionState()

    public init(vm: RetouchEditorViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Batch Portrait Retouching")
                .font(.title3.weight(.semibold))
            Text("Automatically detects faces & skin on each photo with Apple Vision and applies your current skin smoothing, auto acne removal, makeup, and tone settings.")
                .font(.caption)
                .foregroundStyle(.secondary)

            GroupBox("1. Input Portraits (\(selection.selectedInputURLs.count) selected)") {
                HStack {
                    Text(selection.selectedInputURLs.isEmpty ? "No photos selected" : "\(selection.selectedInputURLs.count) photos ready")
                        .font(.callout)
                    Spacer()
                    Button("Select Photos…") {
                        if let urls = pickInputPhotos() {
                            selection.selectedInputURLs = urls
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            GroupBox("2. Output Folder & Format") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(selection.outputFolderURL?.path ?? "Choose destination folder…")
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Choose Folder…") {
                            if let url = pickOutputFolder() {
                                selection.outputFolderURL = url
                            }
                        }
                    }
                    Picker("Format", selection: $vm.exportOptions.format) {
                        ForEach(ExportFormat.allCases) { fmt in
                            Text(fmt.rawValue).tag(fmt)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 4)
            }

            if vm.isExporting || !vm.batchProgressText.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: vm.batchProgressFraction)
                        .tint(.pink)
                    Text(vm.batchProgressText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Button("Close") { dismiss() }
                Spacer()
                Button("Start Batch Retouch") {
                    if let outDir = selection.outputFolderURL {
                        vm.runBatchProcess(inputURLs: selection.selectedInputURLs, outputDirectory: outDir)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.pink)
                .disabled(selection.selectedInputURLs.isEmpty || selection.outputFolderURL == nil || vm.isExporting)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func pickInputPhotos() -> [URL]? {
        let panel = NSOpenPanel()
        panel.title = "Select Portraits for Batch Retouch"
        panel.allowedContentTypes = [.jpeg, .png, .tiff, .heic, .rawImage, .image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.urls : nil
    }

    private func pickOutputFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose Batch Export Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }
}
