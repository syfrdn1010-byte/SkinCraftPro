import Foundation
import Metal
import MetalKit
import CoreGraphics
import CoreImage
import AppKit

public enum MetalRendererError: LocalizedError {
    case metalUnavailable
    case shaderLibraryNotFound
    case pipelineCreationFailed(String)
    case textureCreationFailed
    case commandEncodingFailed

    public var errorDescription: String? {
        switch self {
        case .metalUnavailable:
            return "Apple Silicon Metal GPU device is unavailable."
        case .shaderLibraryNotFound:
            return "Could not locate or compile SkinRetouchShaders.metal."
        case .pipelineCreationFailed(let fn):
            return "Failed to create Metal compute pipeline for kernel '\(fn)'."
        case .textureCreationFailed:
            return "Failed to allocate GPU texture memory."
        case .commandEncodingFailed:
            return "Failed to encode Metal GPU command buffer."
        }
    }
}

/// High-performance Metal compute pipeline engineered for Apple Silicon Unified Memory.
/// Executes multi-pass skin mask computation, automatic/manual acne healing, separable
/// frequency separation, skin tone grading, and facial makeup compositing at interactive 60fps.
public final class MetalRetouchRenderer: @unchecked Sendable {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let gpuName: String
    public let supportsUnifiedMemory: Bool

    private let paintManualMaskPSO: MTLComputePipelineState
    private let computeSkinMaskPSO: MTLComputePipelineState
    private let spotAndAutoAcneHealPSO: MTLComputePipelineState
    private let bilateralSeparablePSO: MTLComputePipelineState
    private let skinAndMakeupCompositePSO: MTLComputePipelineState
    private let aiBeautyReshapePSO: MTLComputePipelineState

    private let ciContext: CIContext

    // Working textures for active interactive session
    private var sourceTexture: MTLTexture?
    private var anatomyMaskTexture: MTLTexture?
    private var makeupZoneTexture: MTLTexture?
    private var semanticSkinTexture: MTLTexture?
    private var eyeDetailTexture: MTLTexture?
    private var manualBrushTexture: MTLTexture?

    private var skinMaskTexture: MTLTexture?
    private var healedTexture: MTLTexture?
    private var fineTempTexture: MTLTexture?
    private var fineBlurTexture: MTLTexture?
    private var mediumTempTexture: MTLTexture?
    private var mediumBlurTexture: MTLTexture?
    private var compositedTexture: MTLTexture?
    private var outputTexture: MTLTexture?

    // Neutral fallback textures (1x1) when no face mask is present
    private let fallbackBlackTex: MTLTexture
    private let fallbackNeutralSculptTex: MTLTexture
    private let fallbackNeutralMaskTex: MTLTexture

    public private(set) var workingSize: CGSize = .zero

    public init() throws {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else {
            throw MetalRendererError.metalUnavailable
        }
        self.device = dev
        self.commandQueue = queue
        self.gpuName = dev.name
        self.supportsUnifiedMemory = dev.hasUnifiedMemory
        self.ciContext = CIContext(mtlDevice: dev, options: [.workingColorSpace: CGColorSpaceCreateDeviceRGB()])

        let library = try Self.loadShaderLibrary(device: dev)

        func makePSO(_ name: String) throws -> MTLComputePipelineState {
            guard let fn = library.makeFunction(name: name) else {
                throw MetalRendererError.pipelineCreationFailed(name)
            }
            return try dev.makeComputePipelineState(function: fn)
        }

        self.paintManualMaskPSO = try makePSO("paintManualMask")
        self.computeSkinMaskPSO = try makePSO("computeSkinMask")
        self.spotAndAutoAcneHealPSO = try makePSO("spotAndAutoAcneHeal")
        self.bilateralSeparablePSO = try makePSO("bilateralSeparable")
        self.skinAndMakeupCompositePSO = try makePSO("skinAndMakeupComposite")
        self.aiBeautyReshapePSO = try makePSO("aiBeautyReshapeAndFinish")

        self.fallbackBlackTex = try Self.makeSolidTexture(device: dev, rgba: [0, 0, 0, 0])
        self.fallbackNeutralSculptTex = try Self.makeSolidTexture(device: dev, rgba: [0, 0, 0, 128])
        self.fallbackNeutralMaskTex = try Self.makeSolidTexture(device: dev, rgba: [128, 128, 128, 255])
    }

    private static func loadShaderLibrary(device: MTLDevice) throws -> MTLLibrary {
        #if SWIFT_PACKAGE
        // 1. Precompiled metallib in SwiftPM module bundle
        if let lib = try? device.makeDefaultLibrary(bundle: Bundle.module) {
            return lib
        }
        #endif
        // 2. Main app bundle metallib (Xcode / .app build)
        if let lib = device.makeDefaultLibrary() {
            return lib
        }
        // 3. Runtime source compilation fallback
        var candidateURLs: [URL?] = [
            Bundle.main.url(forResource: "SkinRetouchShaders", withExtension: "metal")
        ]
        #if SWIFT_PACKAGE
        candidateURLs.insert(Bundle.module.url(forResource: "SkinRetouchShaders", withExtension: "metal"), at: 0)
        candidateURLs.insert(Bundle.module.url(forResource: "SkinRetouchShaders", withExtension: "metal", subdirectory: "Shaders"), at: 1)
        #endif
        for url in candidateURLs.compactMap({ $0 }) {
            if let source = try? String(contentsOf: url, encoding: .utf8) {
                return try device.makeLibrary(source: source, options: nil)
            }
        }
        throw MetalRendererError.shaderLibraryNotFound
    }

    // MARK: - Loading Session Image & Vision Masks

    /// Loads an image into GPU working textures (capped at `maxPreviewDimension` for real-time 60fps interaction).
    public func loadWorkingImage(_ cgImage: CGImage, maxPreviewDimension: Int = 2048) throws {
        let resized = Self.resizeIfNeeded(cgImage, maxDimension: maxPreviewDimension)
        let w = resized.width
        let h = resized.height
        workingSize = CGSize(width: w, height: h)

        sourceTexture = try makeTexture(from: resized, pixelFormat: .rgba8Unorm)
        manualBrushTexture = try makeNeutralMaskTexture(width: min(w, 1024), height: min(h, 1024))

        // Allocate 16-bit float intermediates for banding-free frequency separation & AI beauty warp
        skinMaskTexture = try makeComputeTexture(width: w, height: h, format: .r16Float)
        healedTexture = try makeComputeTexture(width: w, height: h, format: .rgba16Float)
        fineTempTexture = try makeComputeTexture(width: w, height: h, format: .rgba16Float)
        fineBlurTexture = try makeComputeTexture(width: w, height: h, format: .rgba16Float)
        mediumTempTexture = try makeComputeTexture(width: w, height: h, format: .rgba16Float)
        mediumBlurTexture = try makeComputeTexture(width: w, height: h, format: .rgba16Float)
        compositedTexture = try makeComputeTexture(width: w, height: h, format: .rgba16Float)
        outputTexture = try makeComputeTexture(width: w, height: h, format: .rgba8Unorm)

        anatomyMaskTexture = nil
        makeupZoneTexture = nil
        semanticSkinTexture = nil
        eyeDetailTexture = nil
    }

    /// Uploads multi-channel Vision masks generated by FaceDetectionEngine onto GPU.
    public func uploadFaceAnalysisMasks(_ analysis: FaceAnalysisResult) throws {
        if let anatomy = analysis.anatomyMaskImage {
            anatomyMaskTexture = try makeTexture(from: anatomy, pixelFormat: .rgba8Unorm)
        }
        if let makeup = analysis.makeupZoneMaskImage {
            makeupZoneTexture = try makeTexture(from: makeup, pixelFormat: .rgba8Unorm)
        }
        if let semantic = analysis.semanticSkinMaskImage {
            semanticSkinTexture = try makeTexture(from: semantic, pixelFormat: .rgba8Unorm)
        }
        if let eye = analysis.eyeDetailMaskImage {
            eyeDetailTexture = try makeTexture(from: eye, pixelFormat: .rgba8Unorm)
        }
    }

    public func updateMakeupZoneMask(_ cgImage: CGImage?) throws {
        if let img = cgImage {
            makeupZoneTexture = try makeTexture(from: img, pixelFormat: .rgba8Unorm)
        }
    }

    // MARK: - Interactive Manual Skin Mask Brush

    public func paintManualMask(
        from prevPoint: CGPoint,
        to point: CGPoint,
        radius: Float,
        hardness: Float,
        opacity: Float,
        mode: Int32
    ) {
        guard let manualTex = manualBrushTexture,
              let cb = commandQueue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else { return }

        var params = GPUBrushStrokeParams(
            center: SIMD2<Float>(Float(point.x), Float(point.y)),
            prevCenter: SIMD2<Float>(Float(prevPoint.x), Float(prevPoint.y)),
            radius: radius,
            hardness: hardness,
            opacity: opacity,
            mode: mode
        )

        enc.setComputePipelineState(paintManualMaskPSO)
        enc.setTexture(manualTex, index: 0)
        enc.setBytes(&params, length: MemoryLayout<GPUBrushStrokeParams>.stride, index: 0)
        dispatch2D(encoder: enc, pso: paintManualMaskPSO, width: manualTex.width, height: manualTex.height)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
    }

    public func resetManualMask() {
        guard let manualTex = manualBrushTexture else { return }
        let count = manualTex.width * manualTex.height
        let neutralBytes = [UInt8](repeating: 128, count: count)
        manualTex.replace(
            region: MTLRegionMake2D(0, 0, manualTex.width, manualTex.height),
            mipmapLevel: 0,
            withBytes: neutralBytes,
            bytesPerRow: manualTex.width
        )
    }

    /// Captures manual brush mask bytes for undo/redo or full-res export.
    public func snapshotManualMask() -> (data: Data, width: Int, height: Int)? {
        guard let tex = manualBrushTexture else { return nil }
        var bytes = [UInt8](repeating: 128, count: tex.width * tex.height)
        tex.getBytes(
            &bytes,
            bytesPerRow: tex.width,
            from: MTLRegionMake2D(0, 0, tex.width, tex.height),
            mipmapLevel: 0
        )
        return (Data(bytes), tex.width, tex.height)
    }

    public func restoreManualMask(data: Data, width: Int, height: Int) {
        guard let tex = manualBrushTexture, tex.width == width, tex.height == height else { return }
        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress else { return }
            tex.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: ptr,
                bytesPerRow: width
            )
        }
    }

    // MARK: - Interactive Preview Render Pass

    public func renderPreview(
        settings: RetouchSettings,
        skinProfile: AdaptiveSkinProfile,
        faces: [DetectedFaceGeometry] = [],
        hasFace: Bool,
        compareMode: CompareMode,
        splitPosition: Float
    ) throws -> CGImage {
        guard let src = sourceTexture,
              let skinMask = skinMaskTexture,
              let healed = healedTexture,
              let fineTemp = fineTempTexture,
              let fineBlur = fineBlurTexture,
              let medTemp = mediumTempTexture,
              let medBlur = mediumBlurTexture,
              let compTex = compositedTexture,
              let outTex = outputTexture else {
            throw MetalRendererError.textureCreationFailed
        }

        try encodePipeline(
            source: src,
            anatomy: anatomyMaskTexture ?? fallbackBlackTex,
            makeupZone: makeupZoneTexture ?? fallbackNeutralSculptTex,
            semanticSkin: semanticSkinTexture ?? fallbackBlackTex,
            eyeDetail: eyeDetailTexture ?? fallbackBlackTex,
            manualMask: manualBrushTexture ?? fallbackNeutralMaskTex,
            skinMaskOut: skinMask,
            healedOut: healed,
            fineTemp: fineTemp,
            fineBlur: fineBlur,
            mediumTemp: medTemp,
            mediumBlur: medBlur,
            compositedOut: compTex,
            finalOut: outTex,
            settings: settings,
            skinProfile: skinProfile,
            faces: faces,
            hasFace: hasFace,
            compareMode: compareMode,
            splitPosition: splitPosition
        )

        return try makeCGImage(from: outTex)
    }

    // MARK: - Full-Resolution Export Render

    public func renderFullResolutionExport(
        sourceImage: CGImage,
        analysis: FaceAnalysisResult?,
        settings: RetouchSettings,
        manualMaskSnapshot: (data: Data, width: Int, height: Int)? = nil
    ) throws -> CGImage {
        let w = sourceImage.width
        let h = sourceImage.height

        let src = try makeTexture(from: sourceImage, pixelFormat: .rgba8Unorm)
        let anatomy = try analysis?.anatomyMaskImage.map { try makeTexture(from: $0, pixelFormat: .rgba8Unorm) } ?? fallbackBlackTex
        let makeup = try analysis?.makeupZoneMaskImage.map { try makeTexture(from: $0, pixelFormat: .rgba8Unorm) } ?? fallbackNeutralSculptTex
        let semanticSkin = try analysis?.semanticSkinMaskImage.map { try makeTexture(from: $0, pixelFormat: .rgba8Unorm) } ?? fallbackBlackTex
        let eye = try analysis?.eyeDetailMaskImage.map { try makeTexture(from: $0, pixelFormat: .rgba8Unorm) } ?? fallbackBlackTex

        let manual: MTLTexture
        if let snap = manualMaskSnapshot {
            manual = try makeNeutralMaskTexture(width: snap.width, height: snap.height)
            snap.data.withUnsafeBytes { raw in
                if let ptr = raw.baseAddress {
                    manual.replace(
                        region: MTLRegionMake2D(0, 0, snap.width, snap.height),
                        mipmapLevel: 0,
                        withBytes: ptr,
                        bytesPerRow: snap.width
                    )
                }
            }
        } else {
            manual = try makeNeutralMaskTexture(width: 64, height: 64)
        }

        let skinMask = try makeComputeTexture(width: w, height: h, format: .r16Float)
        let healed = try makeComputeTexture(width: w, height: h, format: .rgba16Float)
        let fineTemp = try makeComputeTexture(width: w, height: h, format: .rgba16Float)
        let fineBlur = try makeComputeTexture(width: w, height: h, format: .rgba16Float)
        let medTemp = try makeComputeTexture(width: w, height: h, format: .rgba16Float)
        let medBlur = try makeComputeTexture(width: w, height: h, format: .rgba16Float)
        let compTex = try makeComputeTexture(width: w, height: h, format: .rgba16Float)
        let outTex = try makeComputeTexture(width: w, height: h, format: .rgba8Unorm)

        var exportSettings = settings
        exportSettings.skinMask.showMaskOverlay = false

        try encodePipeline(
            source: src,
            anatomy: anatomy,
            makeupZone: makeup,
            semanticSkin: semanticSkin,
            eyeDetail: eye,
            manualMask: manual,
            skinMaskOut: skinMask,
            healedOut: healed,
            fineTemp: fineTemp,
            fineBlur: fineBlur,
            mediumTemp: medTemp,
            mediumBlur: medBlur,
            compositedOut: compTex,
            finalOut: outTex,
            settings: exportSettings,
            skinProfile: analysis?.skinProfile ?? .universalFallback,
            faces: analysis?.faces ?? [],
            hasFace: analysis?.hasFaces ?? false,
            compareMode: .edited,
            splitPosition: 0.5
        )

        return try makeCGImage(from: outTex)
    }

    // MARK: - Core Multi-Pass Compute Pipeline Execution

    private func encodePipeline(
        source: MTLTexture,
        anatomy: MTLTexture,
        makeupZone: MTLTexture,
        semanticSkin: MTLTexture,
        eyeDetail: MTLTexture,
        manualMask: MTLTexture,
        skinMaskOut: MTLTexture,
        healedOut: MTLTexture,
        fineTemp: MTLTexture,
        fineBlur: MTLTexture,
        mediumTemp: MTLTexture,
        mediumBlur: MTLTexture,
        compositedOut: MTLTexture,
        finalOut: MTLTexture,
        settings: RetouchSettings,
        skinProfile: AdaptiveSkinProfile,
        faces: [DetectedFaceGeometry],
        hasFace: Bool,
        compareMode: CompareMode,
        splitPosition: Float
    ) throws {
        guard let cb = commandQueue.makeCommandBuffer() else {
            throw MetalRendererError.commandEncodingFailed
        }

        let w = source.width
        let h = source.height

        var uniforms = GPUSkinRetouchUniforms(
            settings: settings,
            skinProfile: skinProfile,
            hasFace: hasFace,
            compareMode: compareMode,
            splitPosition: splitPosition,
            manualSpotCount: settings.blemish.manualSpots.count
        )

        var gpuSpots = settings.blemish.manualSpots.prefix(120).map { GPUHealSpot(from: $0) }
        if gpuSpots.isEmpty {
            gpuSpots.append(GPUHealSpot(from: HealSpot(centerX: -1, centerY: -1, radius: 0.001, strength: 0)))
        }

        var aiUniforms = GPUAIBeautyUniforms(
            settings: settings,
            compareMode: compareMode,
            splitPosition: splitPosition,
            faceCount: faces.count
        )
        var gpuFaces = faces.prefix(4).map { GPUFaceWarpAnchor(from: $0) }
        if gpuFaces.isEmpty {
            gpuFaces.append(.empty)
        }

        // Resolution-adaptive bilateral radii so results look identical at preview & 45MP export
        let resScale = max(0.5, Float(min(w, h)) / 1024.0)
        let fineRadius = Int32(max(2, min(10, Int(round(3.0 * resScale)))))
        let medRadius  = Int32(max(5, min(24, Int(round((9.0 + Double(settings.smoothing.largeUnevenness) * 7.0) * Double(resScale))))))

        // PASS 1: Compute Adaptive Human-Only Skin Mask (Anti-Clothing)
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(computeSkinMaskPSO)
            enc.setTexture(source, index: 0)
            enc.setTexture(anatomy, index: 1)
            enc.setTexture(semanticSkin, index: 2)
            enc.setTexture(manualMask, index: 3)
            enc.setTexture(skinMaskOut, index: 4)
            enc.setBytes(&uniforms, length: MemoryLayout<GPUSkinRetouchUniforms>.stride, index: 0)
            dispatch2D(encoder: enc, pso: computeSkinMaskPSO, width: w, height: h)
            enc.endEncoding()
        }

        // PASS 2: Auto Acne Detection & Manual Spot Healing
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(spotAndAutoAcneHealPSO)
            enc.setTexture(source, index: 0)
            enc.setTexture(skinMaskOut, index: 1)
            enc.setTexture(healedOut, index: 2)
            enc.setBytes(&uniforms, length: MemoryLayout<GPUSkinRetouchUniforms>.stride, index: 0)
            enc.setBytes(&gpuSpots, length: MemoryLayout<GPUHealSpot>.stride * gpuSpots.count, index: 1)
            dispatch2D(encoder: enc, pso: spotAndAutoAcneHealPSO, width: w, height: h)
            enc.endEncoding()
        }

        // PASS 3A: Fine Scale Separable Bilateral Filter (for High-Frequency Pores)
        var fineH = GPUBilateralParams(radius: fineRadius, spatialSigma: Float(fineRadius) * 0.65, rangeSigma: 0.085, horizontal: true)
        var fineV = GPUBilateralParams(radius: fineRadius, spatialSigma: Float(fineRadius) * 0.65, rangeSigma: 0.085, horizontal: false)
        encodeBilateral(cb: cb, input: healedOut, output: fineTemp, params: &fineH)
        encodeBilateral(cb: cb, input: fineTemp, output: fineBlur, params: &fineV)

        // PASS 3B: Medium/Large Scale Separable Bilateral Filter (for Skin Unevenness & Wrinkles)
        let medRangeSigma: Float = 0.11 + settings.smoothing.mediumDefects * 0.085
        var medH = GPUBilateralParams(radius: medRadius, spatialSigma: Float(medRadius) * 0.72, rangeSigma: medRangeSigma, horizontal: true)
        var medV = GPUBilateralParams(radius: medRadius, spatialSigma: Float(medRadius) * 0.72, rangeSigma: medRangeSigma, horizontal: false)
        encodeBilateral(cb: cb, input: fineBlur, output: mediumTemp, params: &medH)
        encodeBilateral(cb: cb, input: mediumTemp, output: mediumBlur, params: &medV)

        // PASS 4: Frequency Separation + Skin Tone + Makeup Composite
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(skinAndMakeupCompositePSO)
            enc.setTexture(source, index: 0)
            enc.setTexture(healedOut, index: 1)
            enc.setTexture(fineBlur, index: 2)
            enc.setTexture(mediumBlur, index: 3)
            enc.setTexture(skinMaskOut, index: 4)
            enc.setTexture(anatomy, index: 5)
            enc.setTexture(makeupZone, index: 6)
            enc.setTexture(eyeDetail, index: 7)
            enc.setTexture(compositedOut, index: 8)
            enc.setBytes(&uniforms, length: MemoryLayout<GPUSkinRetouchUniforms>.stride, index: 0)
            dispatch2D(encoder: enc, pso: skinAndMakeupCompositePSO, width: w, height: h)
            enc.endEncoding()
        }

        // PASS 5: AI Beauty Face Sculpt (RBF Landmark Warp), 3D Relight, Glass Skin Glow & Split Compare
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(aiBeautyReshapePSO)
            enc.setTexture(source, index: 0)
            enc.setTexture(compositedOut, index: 1)
            enc.setTexture(fineBlur, index: 2)
            enc.setTexture(skinMaskOut, index: 3)
            enc.setTexture(finalOut, index: 4)
            enc.setBytes(&aiUniforms, length: MemoryLayout<GPUAIBeautyUniforms>.stride, index: 0)
            enc.setBytes(&gpuFaces, length: MemoryLayout<GPUFaceWarpAnchor>.stride * gpuFaces.count, index: 1)
            dispatch2D(encoder: enc, pso: aiBeautyReshapePSO, width: w, height: h)
            enc.endEncoding()
        }

        cb.commit()
        cb.waitUntilCompleted()
    }

    private func encodeBilateral(
        cb: MTLCommandBuffer,
        input: MTLTexture,
        output: MTLTexture,
        params: inout GPUBilateralParams
    ) {
        guard let enc = cb.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(bilateralSeparablePSO)
        enc.setTexture(input, index: 0)
        enc.setTexture(output, index: 1)
        enc.setBytes(&params, length: MemoryLayout<GPUBilateralParams>.stride, index: 0)
        dispatch2D(encoder: enc, pso: bilateralSeparablePSO, width: output.width, height: output.height)
        enc.endEncoding()
    }

    private func dispatch2D(
        encoder: MTLComputeCommandEncoder,
        pso: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
        let tw = pso.threadExecutionWidth
        let th = max(1, pso.maxTotalThreadsPerThreadgroup / tw)
        let threadsPerGroup = MTLSize(width: tw, height: th, depth: 1)
        let threadsPerGrid = MTLSize(width: width, height: height, depth: 1)
        encoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
    }

    // MARK: - Texture Allocation & CGImage Conversions (Apple Silicon Shared Memory)

    private func makeComputeTexture(width: Int, height: Int, format: MTLPixelFormat) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = supportsUnifiedMemory ? .shared : .managed
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw MetalRendererError.textureCreationFailed
        }
        return tex
    }

    private func makeNeutralMaskTexture(width: Int, height: Int) throws -> MTLTexture {
        let tex = try makeComputeTexture(width: width, height: height, format: .r8Unorm)
        let neutral = [UInt8](repeating: 128, count: width * height)
        tex.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: neutral,
            bytesPerRow: width
        )
        return tex
    }

    private func makeTexture(from cgImage: CGImage, pixelFormat: MTLPixelFormat) throws -> MTLTexture {
        let w = cgImage.width
        let h = cgImage.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()

        // Preserve non-premultiplied alpha if image uses independent channel packing
        let bitmapInfo: UInt32
        if cgImage.alphaInfo == .last || cgImage.alphaInfo == .noneSkipLast {
            bitmapInfo = CGImageAlphaInfo.last.rawValue
        } else {
            bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        }

        if cgImage.alphaInfo == .last, let dataProvider = cgImage.dataProvider, let cfData = dataProvider.data {
            let ptr = CFDataGetBytePtr(cfData)
            let len = min(bytes.count, CFDataGetLength(cfData))
            if let ptr {
                bytes.withUnsafeMutableBytes { dst in
                    dst.copyMemory(from: UnsafeRawBufferPointer(start: ptr, count: len))
                }
            }
        } else {
            guard let ctx = CGContext(
                data: &bytes,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: bitmapInfo
            ) else {
                throw MetalRendererError.textureCreationFailed
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: w,
            height: h,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = supportsUnifiedMemory ? .shared : .managed
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw MetalRendererError.textureCreationFailed
        }
        tex.replace(
            region: MTLRegionMake2D(0, 0, w, h),
            mipmapLevel: 0,
            withBytes: bytes,
            bytesPerRow: w * 4
        )
        return tex
    }

    private static func makeSolidTexture(device: MTLDevice, rgba: [UInt8]) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw MetalRendererError.textureCreationFailed
        }
        tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: rgba, bytesPerRow: 4)
        return tex
    }

    private func makeCGImage(from texture: MTLTexture) throws -> CGImage {
        let w = texture.width
        let h = texture.height
        let bytesPerRow = w * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * h)
        texture.getBytes(
            &bytes,
            bytesPerRow: bytesPerRow,
            from: MTLRegionMake2D(0, 0, w, h),
            mipmapLevel: 0
        )

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(
                width: w,
                height: h,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: cs,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            throw MetalRendererError.textureCreationFailed
        }
        return cg
    }

    private static func resizeIfNeeded(_ image: CGImage, maxDimension: Int) -> CGImage {
        let maxSide = max(image.width, image.height)
        guard maxSide > maxDimension else { return image }
        let scale = Double(maxDimension) / Double(maxSide)
        let newW = max(1, Int((Double(image.width) * scale).rounded()))
        let newH = max(1, Int((Double(image.height) * scale).rounded()))

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: newW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return ctx.makeImage() ?? image
    }
}
