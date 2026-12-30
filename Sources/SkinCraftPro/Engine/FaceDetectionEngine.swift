import Foundation
import Vision
import CoreImage
import CoreGraphics
import CoreVideo
import simd

/// Normalized top-left human upper-body pose landmarks from Apple Vision Neural Engine.
private struct DetectedBodyPose: Sendable {
    var neck: CGPoint?
    var leftShoulder: CGPoint?
    var rightShoulder: CGPoint?
    var leftElbow: CGPoint?
    var rightElbow: CGPoint?
    var leftWrist: CGPoint?
    var rightWrist: CGPoint?
    var root: CGPoint?
}

/// Runs Apple Vision face landmarks, human body pose, and person segmentation on Apple Neural Engine,
/// samples facial skin + clothing + hair chromaticities, and computes geodesic collar-stopped
/// human-skin masks that strictly exclude clothing, hair, and skin-colored backgrounds.
public final class FaceDetectionEngine: @unchecked Sendable {
    private let ciContext: CIContext

    public init(ciContext: CIContext = CIContext(options: [.useSoftwareRenderer: false])) {
        self.ciContext = ciContext
    }

    /// Full analysis pipeline:
    /// Face landmarks + Body pose + Person segmentation + Multi-region sampling + Geodesic anti-clothing mask.
    public func analyze(image: CGImage, blushStyle: BlushStyle = .naturalApple) async throws -> FaceAnalysisResult {
        let startTime = CFAbsoluteTimeGetCurrent()

        let (faces, bodyPoses, personMask) = try await Task.detached(priority: .userInitiated) { [ciContext] () -> ([DetectedFaceGeometry], [DetectedBodyPose], CGImage?) in
            let handler = VNImageRequestHandler(cgImage: image, options: [:])

            let faceRequest = VNDetectFaceLandmarksRequest()
            faceRequest.revision = VNDetectFaceLandmarksRequestRevision3
            faceRequest.constellation = .constellation76Points

            let personRequest = VNGeneratePersonSegmentationRequest()
            personRequest.qualityLevel = .accurate
            personRequest.outputPixelFormat = kCVPixelFormatType_OneComponent8

            let bodyPoseRequest = VNDetectHumanBodyPoseRequest()

            // Run Vision requests (body pose is best-effort for tight close-up portraits)
            try handler.perform([faceRequest, personRequest])
            try? handler.perform([bodyPoseRequest])

            let observations = faceRequest.results ?? []
            let detectedFaces: [DetectedFaceGeometry] = observations.map { obs in
                Self.extractGeometry(from: obs)
            }

            let poses: [DetectedBodyPose] = (bodyPoseRequest.results ?? []).map { obs in
                Self.extractBodyPose(from: obs)
            }

            var personCG: CGImage?
            if let maskBuffer = personRequest.results?.first?.pixelBuffer {
                let ciMask = CIImage(cvPixelBuffer: maskBuffer)
                let scaleX = CGFloat(image.width) / ciMask.extent.width
                let scaleY = CGFloat(image.height) / ciMask.extent.height
                let scaled = ciMask.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
                personCG = ciContext.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }

            return (detectedFaces, poses, personCG)
        }.value

        let maskSize = computeMaskResolution(for: image)
        let workGrid = prepareWorkingGrid(image: image, personMask: personMask, maxSide: 448)

        let skinProfile = sampleSkinHairAndClothingProfile(
            grid: workGrid,
            faces: faces,
            bodyPoses: bodyPoses
        )

        let semanticSkinMask = buildSemanticHumanSkinMask(
            grid: workGrid,
            faces: faces,
            bodyPoses: bodyPoses,
            profile: skinProfile,
            outputSize: maskSize
        )

        let anatomyMask = renderAnatomyMask(faces: faces, size: maskSize)
        let makeupMask = renderMakeupZoneMask(faces: faces, size: maskSize, blushStyle: blushStyle)
        let eyeDetailMask = renderEyeDetailMask(faces: faces, size: maskSize)

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0

        return FaceAnalysisResult(
            faces: faces,
            skinProfile: skinProfile,
            anatomyMaskImage: anatomyMask,
            makeupZoneMaskImage: makeupMask,
            semanticSkinMaskImage: semanticSkinMask,
            eyeDetailMaskImage: eyeDetailMask,
            hasBodyPose: !bodyPoses.isEmpty,
            analysisTimeMs: elapsedMs
        )
    }

    /// Re-renders only the makeup zone mask when user changes blush placement style.
    public func regenerateMakeupZoneMask(
        faces: [DetectedFaceGeometry],
        imageSize: CGSize,
        blushStyle: BlushStyle
    ) -> CGImage? {
        let maxDim: CGFloat = 1024
        let scale = min(1.0, maxDim / max(imageSize.width, imageSize.height))
        let maskSize = CGSize(
            width: max(64, (imageSize.width * scale).rounded()),
            height: max(64, (imageSize.height * scale).rounded())
        )
        return renderMakeupZoneMask(faces: faces, size: maskSize, blushStyle: blushStyle)
    }

    // MARK: - Vision Coordinate Extraction

    private static func extractGeometry(from obs: VNFaceObservation) -> DetectedFaceGeometry {
        let box = obs.boundingBox
        let topLeftBox = CGRect(
            x: box.origin.x,
            y: 1.0 - box.origin.y - box.size.height,
            width: box.size.width,
            height: box.size.height
        )

        func convert(_ region: VNFaceLandmarkRegion2D?) -> NormalizedPolygon {
            guard let region else { return NormalizedPolygon(points: []) }
            let pts = region.normalizedPoints.map { pt -> CGPoint in
                let gx = box.origin.x + pt.x * box.size.width
                let gy = 1.0 - (box.origin.y + pt.y * box.size.height)
                return CGPoint(x: gx, y: gy)
            }
            return NormalizedPolygon(points: pts)
        }

        let leftPupilPoly = convert(obs.landmarks?.leftPupil)
        let rightPupilPoly = convert(obs.landmarks?.rightPupil)

        return DetectedFaceGeometry(
            boundingBox: topLeftBox,
            faceContour: convert(obs.landmarks?.faceContour),
            leftEye: convert(obs.landmarks?.leftEye),
            rightEye: convert(obs.landmarks?.rightEye),
            leftEyebrow: convert(obs.landmarks?.leftEyebrow),
            rightEyebrow: convert(obs.landmarks?.rightEyebrow),
            outerLips: convert(obs.landmarks?.outerLips),
            innerLips: convert(obs.landmarks?.innerLips),
            noseCrest: convert(obs.landmarks?.noseCrest),
            nose: convert(obs.landmarks?.nose),
            leftPupil: leftPupilPoly.points.first,
            rightPupil: rightPupilPoly.points.first,
            rollAngle: obs.roll?.doubleValue ?? 0,
            yawAngle: obs.yaw?.doubleValue ?? 0
        )
    }

    private static func extractBodyPose(from obs: VNHumanBodyPoseObservation) -> DetectedBodyPose {
        func joint(_ name: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
            guard let pt = try? obs.recognizedPoint(name), pt.confidence > 0.25 else { return nil }
            return CGPoint(x: pt.location.x, y: 1.0 - pt.location.y)
        }
        return DetectedBodyPose(
            neck: joint(.neck),
            leftShoulder: joint(.leftShoulder),
            rightShoulder: joint(.rightShoulder),
            leftElbow: joint(.leftElbow),
            rightElbow: joint(.rightElbow),
            leftWrist: joint(.leftWrist),
            rightWrist: joint(.rightWrist),
            root: joint(.root)
        )
    }

    // MARK: - Downscaled Working Grid (RGB + Person Mask + Sobel Edge Map)

    private struct WorkingGrid {
        let width: Int
        let height: Int
        let rgba: [UInt8]
        let person: [Float]
        let edge: [Float]

        func rgbAt(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let idx = (y * width + x) * 4
            return SIMD3<Float>(
                Float(rgba[idx]) / 255.0,
                Float(rgba[idx + 1]) / 255.0,
                Float(rgba[idx + 2]) / 255.0
            )
        }

        func ycbcrAt(_ x: Int, _ y: Int) -> SIMD3<Float> {
            Self.rgbToYCbCr(rgbAt(x, y))
        }

        static func rgbToYCbCr(_ c: SIMD3<Float>) -> SIMD3<Float> {
            let y  = 0.299 * c.x + 0.587 * c.y + 0.114 * c.z
            let cb = 0.5 - 0.168736 * c.x - 0.331264 * c.y + 0.5 * c.z
            let cr = 0.5 + 0.5 * c.x - 0.418688 * c.y - 0.081312 * c.z
            return SIMD3<Float>(y, cb, cr)
        }
    }

    private func prepareWorkingGrid(image: CGImage, personMask: CGImage?, maxSide: Int) -> WorkingGrid {
        let scale = min(1.0, Double(maxSide) / Double(max(image.width, image.height)))
        let w = max(32, Int((Double(image.width) * scale).rounded()))
        let h = max(32, Int((Double(image.height) * scale).rounded()))

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let rgbCS = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: rgbCS,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }

        var personBytes = [UInt8](repeating: 255, count: w * h)
        if let personMask {
            let grayCS = CGColorSpaceCreateDeviceGray()
            if let ctx = CGContext(
                data: &personBytes,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w,
                space: grayCS,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) {
                ctx.interpolationQuality = .medium
                ctx.draw(personMask, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        let person = personBytes.map { Float($0) / 255.0 }

        // Compute multi-channel Sobel edge magnitude (detects shirt collars, hijabs, hairlines, jaw boundaries)
        var luma = [Float](repeating: 0, count: w * h)
        var crArr = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r = Float(rgba[i * 4]) / 255.0
            let g = Float(rgba[i * 4 + 1]) / 255.0
            let b = Float(rgba[i * 4 + 2]) / 255.0
            luma[i] = 0.299 * r + 0.587 * g + 0.114 * b
            crArr[i] = 0.5 + 0.5 * r - 0.418688 * g - 0.081312 * b
        }

        var edge = [Float](repeating: 0, count: w * h)
        if w >= 3 && h >= 3 {
            for y in 1..<(h - 1) {
                let rowUp = (y - 1) * w
                let rowMid = y * w
                let rowDn = (y + 1) * w
                for x in 1..<(w - 1) {
                    let gxL = -luma[rowUp + x - 1] + luma[rowUp + x + 1]
                            - 2 * luma[rowMid + x - 1] + 2 * luma[rowMid + x + 1]
                            - luma[rowDn + x - 1] + luma[rowDn + x + 1]
                    let gyL = -luma[rowUp + x - 1] - 2 * luma[rowUp + x] - luma[rowUp + x + 1]
                            + luma[rowDn + x - 1] + 2 * luma[rowDn + x] + luma[rowDn + x + 1]

                    let gxC = -crArr[rowUp + x - 1] + crArr[rowUp + x + 1]
                            - 2 * crArr[rowMid + x - 1] + 2 * crArr[rowMid + x + 1]
                            - crArr[rowDn + x - 1] + crArr[rowDn + x + 1]
                    let gyC = -crArr[rowUp + x - 1] - 2 * crArr[rowUp + x] - crArr[rowUp + x + 1]
                            + crArr[rowDn + x - 1] + 2 * crArr[rowDn + x] + crArr[rowDn + x + 1]

                    let magL = sqrt(gxL * gxL + gyL * gyL) * 0.25
                    let magC = sqrt(gxC * gxC + gyC * gyC) * 0.55
                    edge[rowMid + x] = min(1.0, magL + magC)
                }
            }
        }

        return WorkingGrid(width: w, height: h, rgba: rgba, person: person, edge: edge)
    }

    // MARK: - Multi-Region Color Sampling (Face Skin + Hair + Clothing/Torso)

    private func sampleSkinHairAndClothingProfile(
        grid: WorkingGrid,
        faces: [DetectedFaceGeometry],
        bodyPoses: [DetectedBodyPose]
    ) -> AdaptiveSkinProfile {
        guard !faces.isEmpty else { return .universalFallback }

        let w = grid.width
        let h = grid.height
        var ycbcrSamples: [SIMD3<Float>] = []
        var rgbSamples: [SIMD3<Float>] = []

        func sampleSkinPatch(center: CGPoint, radiusNorm: CGFloat) {
            let cx = Int(center.x * CGFloat(w))
            let cy = Int(center.y * CGFloat(h))
            let rad = max(2, Int(radiusNorm * CGFloat(min(w, h))))

            for dy in -rad...rad {
                for dx in -rad...rad where dx * dx + dy * dy <= rad * rad {
                    let px = cx + dx
                    let py = cy + dy
                    guard px >= 0, px < w, py >= 0, py < h else { continue }
                    guard grid.person[py * w + px] > 0.5 else { continue }

                    let rgb = grid.rgbAt(px, py)
                    let ycc = WorkingGrid.rgbToYCbCr(rgb)
                    if ycc.x > 0.12 && ycc.x < 0.94 && ycc.y > 0.28 && ycc.y < 0.54 && ycc.z > 0.50 && ycc.z < 0.74 {
                        ycbcrSamples.append(ycc)
                        rgbSamples.append(rgb)
                    }
                }
            }
        }

        for face in faces {
            let leftEyeC = face.leftEye.centroid
            let rightEyeC = face.rightEye.centroid
            let mouthC = face.outerLips.centroid
            let noseC = face.nose.centroid
            let faceW = face.boundingBox.width
            let patchRadius = faceW * 0.07

            if !face.leftEye.points.isEmpty && !face.outerLips.points.isEmpty {
                let leftCheek = CGPoint(
                    x: leftEyeC.x * 0.72 + noseC.x * 0.28 - faceW * 0.04,
                    y: leftEyeC.y * 0.50 + mouthC.y * 0.50
                )
                sampleSkinPatch(center: leftCheek, radiusNorm: patchRadius)

                let rightCheek = CGPoint(
                    x: rightEyeC.x * 0.72 + noseC.x * 0.28 + faceW * 0.04,
                    y: rightEyeC.y * 0.50 + mouthC.y * 0.50
                )
                sampleSkinPatch(center: rightCheek, radiusNorm: patchRadius)
            }

            let forehead = face.estimatedForehead
            if !forehead.points.isEmpty {
                sampleSkinPatch(center: forehead.centroid, radiusNorm: patchRadius * 0.75)
            }
        }

        guard ycbcrSamples.count >= 16 else {
            return .universalFallback
        }

        // Robust trimmed mean (drop extreme 12% luminance tails)
        let sortedIndices = ycbcrSamples.indices.sorted { ycbcrSamples[$0].x < ycbcrSamples[$1].x }
        let trim = max(1, sortedIndices.count / 8)
        let trimmedIndices = sortedIndices[trim..<(sortedIndices.count - trim)]

        var meanYCbCr = SIMD3<Float>(repeating: 0)
        var meanRGB = SIMD3<Float>(repeating: 0)
        for i in trimmedIndices {
            meanYCbCr += ycbcrSamples[i]
            meanRGB += rgbSamples[i]
        }
        let count = Float(trimmedIndices.count)
        meanYCbCr /= count
        meanRGB /= count

        var variance = SIMD3<Float>(repeating: 0)
        for i in trimmedIndices {
            let d = ycbcrSamples[i] - meanYCbCr
            variance += d * d
        }
        // Tighter chroma std dev prevents beige/tan/peach clothing from matching face skin
        let stdYCbCr = SIMD3<Float>(
            max(0.12, min(0.26, sqrt(variance.x / count) * 1.9)),
            max(0.022, min(0.068, sqrt(variance.y / count) * 2.0)),
            max(0.024, min(0.072, sqrt(variance.z / count) * 2.0))
        )

        // Sample Hair / Headscarf color just above forehead
        var hairSamples: [SIMD3<Float>] = []
        for face in faces {
            let topX = face.boundingBox.midX
            let topY = max(0.02, face.boundingBox.minY - face.boundingBox.height * 0.24)
            let rad = max(3, Int(face.boundingBox.width * 0.14 * CGFloat(min(w, h))))
            let cx = Int(topX * CGFloat(w))
            let cy = Int(topY * CGFloat(h))
            for dy in -rad...rad {
                for dx in -rad...rad where dx * dx + dy * dy <= rad * rad {
                    let px = cx + dx, py = cy + dy
                    guard px >= 0, px < w, py >= 0, py < h else { continue }
                    guard grid.person[py * w + px] > 0.65 else { continue }
                    let ycc = grid.ycbcrAt(px, py)
                    if weightedYCbCrDist(ycc, meanYCbCr) > 0.08 {
                        hairSamples.append(ycc)
                    }
                }
            }
        }
        var hairYCbCr = SIMD3<Float>(0.1, 0.5, 0.5)
        var hasHair = false
        if hairSamples.count >= 12 {
            hairYCbCr = hairSamples.reduce(SIMD3<Float>(repeating: 0), +) / Float(hairSamples.count)
            hasHair = weightedYCbCrDist(hairYCbCr, meanYCbCr) > 0.09
        }

        // Sample Clothing / Torso color from chest region below neck/collar (via Body Pose or face geometry)
        var clothingSamples: [SIMD3<Float>] = []
        for face in faces {
            let matchedPose = closestBodyPose(to: face, in: bodyPoses)
            let chestCenter: CGPoint
            let chestRX: CGFloat
            let chestRY: CGFloat

            if let pose = matchedPose, let ls = pose.leftShoulder, let rs = pose.rightShoulder {
                let midShoulder = CGPoint(x: (ls.x + rs.x) * 0.5, y: (ls.y + rs.y) * 0.5)
                let shoulderSpan = max(face.boundingBox.width, hypot(ls.x - rs.x, ls.y - rs.y))
                chestCenter = CGPoint(
                    x: midShoulder.x,
                    y: min(0.95, midShoulder.y + shoulderSpan * 0.36)
                )
                chestRX = shoulderSpan * 0.28
                chestRY = shoulderSpan * 0.16
            } else {
                // Fallback below chin/neck for half-body / headshot portraits
                let chinY = face.faceContour.points.map(\.y).max() ?? face.boundingBox.maxY
                chestCenter = CGPoint(
                    x: face.boundingBox.midX,
                    y: min(0.95, chinY + face.boundingBox.height * 0.72)
                )
                chestRX = face.boundingBox.width * 0.45
                chestRY = face.boundingBox.height * 0.18
            }

            let minX = max(0, Int((chestCenter.x - chestRX) * CGFloat(w)))
            let maxX = min(w - 1, Int((chestCenter.x + chestRX) * CGFloat(w)))
            let minY = max(0, Int((chestCenter.y - chestRY) * CGFloat(h)))
            let maxY = min(h - 1, Int((chestCenter.y + chestRY) * CGFloat(h)))

            if minX < maxX && minY < maxY {
                for py in minY...maxY {
                    for px in minX...maxX {
                        guard grid.person[py * w + px] > 0.72 else { continue }
                        let ycc = grid.ycbcrAt(px, py)
                        // Only treat as clothing sample if distinguishable from cheek skin
                        if weightedYCbCrDist(ycc, meanYCbCr) > 0.045 {
                            clothingSamples.append(ycc)
                        }
                    }
                }
            }
        }

        var clothingYCbCr = SIMD3<Float>(0, 0.5, 0.5)
        var hasClothing = false
        if clothingSamples.count >= 20 {
            clothingYCbCr = clothingSamples.reduce(SIMD3<Float>(repeating: 0), +) / Float(clothingSamples.count)
            hasClothing = weightedYCbCrDist(clothingYCbCr, meanYCbCr) > 0.05
        }

        return AdaptiveSkinProfile(
            meanYCbCr: meanYCbCr,
            stdYCbCr: stdYCbCr,
            meanRGB: meanRGB,
            clothingYCbCr: clothingYCbCr,
            hasClothingSample: hasClothing,
            hairYCbCr: hairYCbCr,
            hasHairSample: hasHair
        )
    }

    private func closestBodyPose(to face: DetectedFaceGeometry, in poses: [DetectedBodyPose]) -> DetectedBodyPose? {
        guard !poses.isEmpty else { return nil }
        let faceCenter = CGPoint(x: face.boundingBox.midX, y: face.boundingBox.maxY)
        return poses.min { a, b in
            let pa = a.neck ?? a.leftShoulder ?? a.rightShoulder ?? CGPoint(x: 10, y: 10)
            let pb = b.neck ?? b.leftShoulder ?? b.rightShoulder ?? CGPoint(x: 10, y: 10)
            return hypot(pa.x - faceCenter.x, pa.y - faceCenter.y) < hypot(pb.x - faceCenter.x, pb.y - faceCenter.y)
        }
    }

    private func weightedYCbCrDist(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let d = a - b
        return sqrt(d.x * d.x * 0.25 + d.y * d.y * 2.2 + d.z * d.z * 2.4)
    }

    // MARK: - Geodesic Collar-Stopped Human Skin Mask Builder (Anti-Clothing)

    /// Builds a 4-channel RGBA8 semantic skin probability map:
    /// - R: Strict Face Only (face oval with hairline/hijab edge-stop & person clip)
    /// - G: Face + Neck (geodesic propagation from face that stops at shirt collars, hijabs & clothing color)
    /// - B: Face + Exposed Body Skin (adds pose-guided open arms/shoulders while blocking torso clothing)
    /// - A: Apple Vision Person Silhouette (guarantees zero background selection)
    private func buildSemanticHumanSkinMask(
        grid: WorkingGrid,
        faces: [DetectedFaceGeometry],
        bodyPoses: [DetectedBodyPose],
        profile: AdaptiveSkinProfile,
        outputSize: CGSize
    ) -> CGImage? {
        let w = grid.width
        let h = grid.height
        let n = w * h
        let workSize = CGSize(width: w, height: h)

        // 1. Rasterize geometric anatomical envelopes on working grid
        let faceSeedBytes = renderGrayscaleChannel(size: workSize, blurSigma: 0.0) { ctx, s in
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            for face in faces {
                // Core inner face seed (cheeks, nose, chin center — guaranteed human skin)
                let box = face.boundingBox
                let seedRect = CGRect(
                    x: (box.minX + box.width * 0.22) * s.width,
                    y: (box.minY + box.height * 0.28) * s.height,
                    width: box.width * 0.56 * s.width,
                    height: box.height * 0.58 * s.height
                )
                ctx.fillEllipse(in: seedRect)
            }
        }

        let faceEnvelopeBytes = renderGrayscaleChannel(size: workSize, blurSigma: 2.5) { ctx, s in
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            for face in faces {
                let oval = face.fullFaceOval.points
                if oval.count >= 3 {
                    self.addSmoothClosedPath(points: oval, in: ctx, size: s)
                    ctx.fillPath()
                } else {
                    ctx.fillEllipse(in: CGRect(
                        x: face.boundingBox.minX * s.width,
                        y: face.boundingBox.minY * s.height,
                        width: face.boundingBox.width * s.width,
                        height: face.boundingBox.height * s.height
                    ))
                }
            }
        }

        // Anatomical neck trapezoid strictly bounded between chin and upper clavicle/shoulders
        let neckEnvelopeBytes = renderGrayscaleChannel(size: workSize, blurSigma: 3.0) { ctx, s in
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            for face in faces {
                let pose = self.closestBodyPose(to: face, in: bodyPoses)
                let chinY = face.faceContour.points.map(\.y).max() ?? face.boundingBox.maxY
                let jawMidX = face.boundingBox.midX
                let fw = face.boundingBox.width
                let fh = face.boundingBox.height

                let neckBottomY: CGFloat
                let neckHalfTop = fw * 0.36
                let neckHalfBottom: CGFloat
                if let p = pose, let neckPt = p.neck {
                    neckBottomY = min(0.98, max(chinY + fh * 0.22, neckPt.y + fh * 0.14))
                    if let ls = p.leftShoulder, let rs = p.rightShoulder {
                        neckHalfBottom = min(fw * 0.72, hypot(ls.x - rs.x, ls.y - rs.y) * 0.34)
                    } else {
                        neckHalfBottom = fw * 0.48
                    }
                } else {
                    neckBottomY = min(0.98, chinY + fh * 0.52)
                    neckHalfBottom = fw * 0.46
                }

                let topY = (chinY - fh * 0.08) * s.height
                let botY = neckBottomY * s.height
                ctx.beginPath()
                ctx.move(to: CGPoint(x: (jawMidX - neckHalfTop) * s.width, y: topY))
                ctx.addLine(to: CGPoint(x: (jawMidX + neckHalfTop) * s.width, y: topY))
                ctx.addLine(to: CGPoint(x: (jawMidX + neckHalfBottom) * s.width, y: botY))
                ctx.addLine(to: CGPoint(x: (jawMidX - neckHalfBottom) * s.width, y: botY))
                ctx.closePath()
                ctx.fillPath()
            }
        }

        // Pose-guided limbs (arms/wrists/upper collarbones) for Face + Body mode, excluding torso shirt area
        let limbsEnvelopeBytes = renderGrayscaleChannel(size: workSize, blurSigma: 3.5) { ctx, s in
            ctx.setStrokeColor(gray: 1.0, alpha: 1.0)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for pose in bodyPoses {
                let refSpan: CGFloat
                if let ls = pose.leftShoulder, let rs = pose.rightShoulder {
                    refSpan = max(0.08, hypot(ls.x - rs.x, ls.y - rs.y))
                } else {
                    refSpan = 0.22
                }
                let limbWidth = max(12.0, refSpan * 0.26 * min(s.width, s.height))
                ctx.setLineWidth(limbWidth)

                let segments: [(CGPoint?, CGPoint?)] = [
                    (pose.leftShoulder, pose.leftElbow),
                    (pose.leftElbow, pose.leftWrist),
                    (pose.rightShoulder, pose.rightElbow),
                    (pose.rightElbow, pose.rightWrist)
                ]
                for (a, b) in segments {
                    guard let p1 = a, let p2 = b else { continue }
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: p1.x * s.width, y: p1.y * s.height))
                    ctx.addLine(to: CGPoint(x: p2.x * s.width, y: p2.y * s.height))
                    ctx.strokePath()
                }
            }
        }

        // 2. Per-pixel step traversal cost for geodesic collar-stop propagation
        // Low cost on continuous skin matching cheek chromaticity; HIGH barrier on Sobel edges (collars/hijabs/hair)
        // and clothing/hair colors!
        var stepCost = [Float](repeating: 100.0, count: n)
        var strictSkinMatch = [Float](repeating: 0.0, count: n)

        let invStd = SIMD3<Float>(
            1.0 / max(profile.stdYCbCr.x * 1.25, 0.08),
            1.0 / max(profile.stdYCbCr.y * 1.15, 0.025),
            1.0 / max(profile.stdYCbCr.z * 1.15, 0.028)
        )

        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                let idx = row + x
                let pVal = grid.person[idx]
                if pVal < 0.25 {
                    stepCost[idx] = 50.0
                    continue
                }

                let ycc = grid.ycbcrAt(x, y)
                let d = (ycc - profile.meanYCbCr) * invStd
                let skinDist = sqrt(d.x * d.x * 0.28 + d.y * d.y * 1.35 + d.z * d.z * 1.45)

                // Universal human skin chroma bounds (rejects non-skin fabrics)
                let inUniversal = (ycc.x > 0.08 && ycc.y > 0.26 && ycc.y < 0.56 && ycc.z > 0.49 && ycc.z < 0.76)

                // Check active competition against sampled clothing & hair colors
                var nonSkinPenalty: Float = 0.0
                if profile.hasClothingSample {
                    let distSkin = weightedYCbCrDist(ycc, profile.meanYCbCr)
                    let distCloth = weightedYCbCrDist(ycc, profile.clothingYCbCr)
                    if distCloth < distSkin * 0.92 {
                        nonSkinPenalty += 6.5
                    }
                }
                if profile.hasHairSample {
                    let distSkin = weightedYCbCrDist(ycc, profile.meanYCbCr)
                    let distHair = weightedYCbCrDist(ycc, profile.hairYCbCr)
                    if distHair < distSkin * 0.85 {
                        nonSkinPenalty += 5.5
                    }
                }

                // Strong edge barrier (shirt collar, hijab edge, hairline, shadow crease)
                let edgeBarrier = pow(grid.edge[idx], 1.25) * 14.0
                let colorCost = max(0.0, skinDist - 0.65) * 1.85 + (inUniversal ? 0.0 : 4.0)
                let personPenalty = (1.0 - pVal) * 8.0

                stepCost[idx] = 0.035 + colorCost + edgeBarrier + nonSkinPenalty + personPenalty

                // Strict color match score used for pose-guided open limbs
                if inUniversal && nonSkinPenalty < 1.0 && pVal > 0.65 {
                    let match = max(0.0, min(1.0, 1.0 - (skinDist - 0.85) / 1.15))
                    strictSkinMatch[idx] = match
                }
            }
        }

        // 3. Fast 4-pass 2D Geodesic Distance Transform from Face Seeds (runs in ~3ms on Apple Silicon!)
        var geoDist = [Float](repeating: 100.0, count: n)
        for i in 0..<n {
            if faceSeedBytes[i] > 128 && grid.person[i] > 0.35 {
                geoDist[i] = 0.0
            }
        }

        if !faces.isEmpty {
            let maxNormStep: Float = 1.0 / Float(max(w, h))
            // Run 2 full bi-directional sweeps (4 passes total) for accurate geodesic connectivity around curves
            for _ in 0..<2 {
                // Forward sweep (top-left -> bottom-right)
                for y in 1..<(h - 1) {
                    let row = y * w
                    let upRow = (y - 1) * w
                    for x in 1..<(w - 1) {
                        let idx = row + x
                        let c = stepCost[idx] * maxNormStep * 28.0
                        let dLeft = geoDist[idx - 1] + c
                        let dUp = geoDist[upRow + x] + c
                        let dDiagL = geoDist[upRow + x - 1] + c * 1.414
                        let dDiagR = geoDist[upRow + x + 1] + c * 1.414
                        let best = min(min(dLeft, dUp), min(dDiagL, dDiagR))
                        if best < geoDist[idx] { geoDist[idx] = best }
                    }
                }
                // Backward sweep (bottom-right -> top-left)
                for y in stride(from: h - 2, through: 1, by: -1) {
                    let row = y * w
                    let dnRow = (y + 1) * w
                    for x in stride(from: w - 2, through: 1, by: -1) {
                        let idx = row + x
                        let c = stepCost[idx] * maxNormStep * 28.0
                        let dRight = geoDist[idx + 1] + c
                        let dDown = geoDist[dnRow + x] + c
                        let dDiagR = geoDist[dnRow + x + 1] + c * 1.414
                        let dDiagL = geoDist[dnRow + x - 1] + c * 1.414
                        let best = min(min(dRight, dDown), min(dDiagR, dDiagL))
                        if best < geoDist[idx] { geoDist[idx] = best }
                    }
                }
            }
        }

        // 4. Convert geodesic distances & anatomical envelopes into 4 clean uint8 channels
        var rFaceOnly = [UInt8](repeating: 0, count: n)
        var gFaceNeck = [UInt8](repeating: 0, count: n)
        var bFaceBody = [UInt8](repeating: 0, count: n)
        var aPerson   = [UInt8](repeating: 0, count: n)

        for i in 0..<n {
            let pVal = grid.person[i]
            let faceEnv = Float(faceEnvelopeBytes[i]) / 255.0
            let neckEnv = Float(neckEnvelopeBytes[i]) / 255.0
            let limbEnv = Float(limbsEnvelopeBytes[i]) / 255.0

            // Smooth geodesic acceptance curve: drops sharply to 0 behind shirt collar or hairline!
            let gd = geoDist[i]
            let geoFaceProb = smoothstep(2.45, 0.95, gd)
            let geoNeckProb = smoothstep(2.85, 1.15, gd)

            // R: Strict Face Only (face oval clipped by person mask & geodesic hairline boundary)
            let faceOnlyVal = faceEnv * pVal * max(faceEnv * 0.45, geoFaceProb)

            // G: Face + Neck (face + collar-stopped neck within anatomical neck envelope)
            let neckConnected = neckEnv * pVal * geoNeckProb
            let faceNeckVal = max(faceOnlyVal, neckConnected)

            // B: Face + Exposed Body (adds pose-guided arms/hands with strict skin match & anti-clothing)
            let exposedLimbs = limbEnv * pVal * strictSkinMatch[i]
            let faceBodyVal = max(faceNeckVal, exposedLimbs)

            rFaceOnly[i] = UInt8(max(0, min(255, Int(faceOnlyVal * 255.0))))
            gFaceNeck[i] = UInt8(max(0, min(255, Int(faceNeckVal * 255.0))))
            bFaceBody[i] = UInt8(max(0, min(255, Int(faceBodyVal * 255.0))))
            aPerson[i]   = UInt8(max(0, min(255, Int(pVal * 255.0))))
        }

        // Lightly feather the semantic channels so transitions along jaw/collar are natural
        let smoothR = featherGrayscaleBuffer(rFaceOnly, size: workSize, sigma: 1.4, targetSize: outputSize)
        let smoothG = featherGrayscaleBuffer(gFaceNeck, size: workSize, sigma: 1.6, targetSize: outputSize)
        let smoothB = featherGrayscaleBuffer(bFaceBody, size: workSize, sigma: 1.8, targetSize: outputSize)
        let smoothA = featherGrayscaleBuffer(aPerson, size: workSize, sigma: 1.0, targetSize: outputSize)

        return packRGBA(r: smoothR, g: smoothG, b: smoothB, a: smoothA, size: outputSize)
    }

    private func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = max(0.0, min(1.0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3.0 - 2.0 * t)
    }

    private func featherGrayscaleBuffer(
        _ bytes: [UInt8],
        size: CGSize,
        sigma: Double,
        targetSize: CGSize
    ) -> [UInt8] {
        let w = Int(size.width)
        let h = Int(size.height)
        let tw = Int(targetSize.width)
        let th = Int(targetSize.height)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              var cg = CGImage(
                width: w,
                height: h,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: w,
                space: cs,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return [UInt8](repeating: 0, count: tw * th)
        }

        if sigma > 0.2 {
            cg = blurChannelImage(cg, radius: sigma)
        }

        var out = [UInt8](repeating: 0, count: tw * th)
        if let ctx = CGContext(
            data: &out,
            width: tw,
            height: th,
            bitsPerComponent: 8,
            bytesPerRow: tw,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) {
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: tw, height: th))
        }
        return out
    }

    // MARK: - Multi-Channel Mask Rasterization

    private func computeMaskResolution(for image: CGImage) -> CGSize {
        let maxDim: CGFloat = 1024
        let scale = min(1.0, maxDim / CGFloat(max(image.width, image.height)))
        return CGSize(
            width: max(64, (CGFloat(image.width) * scale).rounded()),
            height: max(64, (CGFloat(image.height) * scale).rounded())
        )
    }

    private func addSmoothClosedPath(points: [CGPoint], in ctx: CGContext, size: CGSize) {
        guard points.count >= 3 else { return }
        let scaled = points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        ctx.beginPath()
        let firstMid = CGPoint(
            x: (scaled.last!.x + scaled[0].x) * 0.5,
            y: (scaled.last!.y + scaled[0].y) * 0.5
        )
        ctx.move(to: firstMid)
        for i in 0..<scaled.count {
            let p1 = scaled[i]
            let p2 = scaled[(i + 1) % scaled.count]
            let mid = CGPoint(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5)
            ctx.addQuadCurve(to: mid, control: p1)
        }
        ctx.closePath()
    }

    private func blurChannelImage(_ cgImage: CGImage, radius: Double) -> CGImage {
        let ci = CIImage(cgImage: cgImage)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: radius)
            .cropped(to: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        return ciContext.createCGImage(ci, from: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)) ?? cgImage
    }

    private func renderGrayscaleChannel(size: CGSize, blurSigma: Double, draw: (CGContext, CGSize) -> Void) -> [UInt8] {
        let w = Int(size.width)
        let h = Int(size.height)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return [UInt8](repeating: 0, count: w * h)
        }

        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(origin: .zero, size: size))

        // Top-left coordinates
        ctx.saveGState()
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setAllowsAntialiasing(true)
        draw(ctx, size)
        ctx.restoreGState()

        guard var cg = ctx.makeImage() else {
            return [UInt8](repeating: 0, count: w * h)
        }
        if blurSigma > 0.2 {
            cg = blurChannelImage(cg, radius: blurSigma)
        }

        var buffer = [UInt8](repeating: 0, count: w * h)
        if let readCtx = CGContext(
            data: &buffer,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) {
            readCtx.draw(cg, in: CGRect(origin: .zero, size: size))
        }
        return buffer
    }

    private func packRGBA(r: [UInt8], g: [UInt8], b: [UInt8], a: [UInt8], size: CGSize) -> CGImage? {
        let w = Int(size.width)
        let h = Int(size.height)
        let count = w * h
        var rgba = [UInt8](repeating: 0, count: count * 4)
        for i in 0..<count {
            rgba[i * 4 + 0] = r[i]
            rgba[i * 4 + 1] = g[i]
            rgba[i * 4 + 2] = b[i]
            rgba[i * 4 + 3] = a[i]
        }

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// Packs R=FaceSkin, G=OuterLips(minus inner), B=Eyes+Brows exclusion, A=InnerMouth/Teeth.
    private func renderAnatomyMask(faces: [DetectedFaceGeometry], size: CGSize) -> CGImage? {
        let blurScale = Double(min(size.width, size.height)) / 512.0

        let rChannel = renderGrayscaleChannel(size: size, blurSigma: 6.0 * blurScale) { ctx, s in
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            for face in faces {
                let oval = face.fullFaceOval.points
                if oval.count >= 3 {
                    self.addSmoothClosedPath(points: oval, in: ctx, size: s)
                    ctx.fillPath()
                } else {
                    let rect = CGRect(
                        x: face.boundingBox.origin.x * s.width,
                        y: face.boundingBox.origin.y * s.height,
                        width: face.boundingBox.width * s.width,
                        height: face.boundingBox.height * s.height
                    )
                    ctx.fillEllipse(in: rect)
                }
            }
        }

        let gChannel = renderGrayscaleChannel(size: size, blurSigma: 2.0 * blurScale) { ctx, s in
            for face in faces {
                if face.outerLips.points.count >= 3 {
                    ctx.setFillColor(gray: 1.0, alpha: 1.0)
                    self.addSmoothClosedPath(points: face.outerLips.points, in: ctx, size: s)
                    ctx.fillPath()
                }
                if face.innerLips.points.count >= 3 {
                    ctx.setFillColor(gray: 0.0, alpha: 1.0)
                    self.addSmoothClosedPath(points: face.innerLips.points, in: ctx, size: s)
                    ctx.fillPath()
                }
            }
        }

        let bChannel = renderGrayscaleChannel(size: size, blurSigma: 3.0 * blurScale) { ctx, s in
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            for face in faces {
                for poly in [face.leftEye, face.rightEye, face.leftEyebrow, face.rightEyebrow] {
                    if poly.points.count >= 3 {
                        self.addSmoothClosedPath(points: poly.points, in: ctx, size: s)
                        ctx.fillPath()
                    }
                }
                ctx.setStrokeColor(gray: 1.0, alpha: 1.0)
                ctx.setLineWidth(max(2.0, face.boundingBox.width * s.width * 0.025))
                ctx.setLineJoin(.round)
                ctx.setLineCap(.round)
                for poly in [face.leftEye, face.rightEye, face.leftEyebrow, face.rightEyebrow] {
                    if poly.points.count >= 3 {
                        self.addSmoothClosedPath(points: poly.points, in: ctx, size: s)
                        ctx.strokePath()
                    }
                }
            }
        }

        let aChannel = renderGrayscaleChannel(size: size, blurSigma: 1.6 * blurScale) { ctx, s in
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            for face in faces where face.innerLips.points.count >= 3 {
                self.addSmoothClosedPath(points: face.innerLips.points, in: ctx, size: s)
                ctx.fillPath()
            }
        }

        return packRGBA(r: rChannel, g: gChannel, b: bChannel, a: aChannel, size: size)
    }

    /// Packs R=CheekBlush, G=Eyeshadow, B=UnderEye, A=Contour(<128)/Highlight(>128) centered at 128.
    private func renderMakeupZoneMask(
        faces: [DetectedFaceGeometry],
        size: CGSize,
        blushStyle: BlushStyle
    ) -> CGImage? {
        let blurScale = Double(min(size.width, size.height)) / 512.0

        let rChannel = renderGrayscaleChannel(size: size, blurSigma: 18.0 * blurScale) { ctx, s in
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            for face in faces {
                let leftEye = face.leftEye.centroid
                let rightEye = face.rightEye.centroid
                let mouth = face.outerLips.centroid
                let fw = face.boundingBox.width * s.width
                let fh = face.boundingBox.height * s.height

                guard !face.leftEye.points.isEmpty, !face.rightEye.points.isEmpty else { continue }

                let (offsetXFactor, offsetYFactor, rxFactor, ryFactor): (CGFloat, CGFloat, CGFloat, CGFloat) = {
                    switch blushStyle {
                    case .naturalApple:
                        return (0.04, 0.44, 0.17, 0.13)
                    case .sculptedCheek:
                        return (0.11, 0.40, 0.21, 0.10)
                    case .sunKissed:
                        return (0.00, 0.36, 0.20, 0.11)
                    }
                }()

                let leftCenter = CGPoint(
                    x: (leftEye.x * s.width) - fw * offsetXFactor,
                    y: leftEye.y * s.height * (1 - offsetYFactor) + mouth.y * s.height * offsetYFactor
                )
                let rightCenter = CGPoint(
                    x: (rightEye.x * s.width) + fw * offsetXFactor,
                    y: rightEye.y * s.height * (1 - offsetYFactor) + mouth.y * s.height * offsetYFactor
                )

                let rx = fw * rxFactor
                let ry = fh * ryFactor

                ctx.fillEllipse(in: CGRect(x: leftCenter.x - rx, y: leftCenter.y - ry, width: rx * 2, height: ry * 2))
                ctx.fillEllipse(in: CGRect(x: rightCenter.x - rx, y: rightCenter.y - ry, width: rx * 2, height: ry * 2))

                if blushStyle == .sunKissed && !face.nose.points.isEmpty {
                    let bridge = CGPoint(
                        x: (leftCenter.x + rightCenter.x) * 0.5,
                        y: (leftCenter.y + rightCenter.y) * 0.5 - fh * 0.04
                    )
                    ctx.setFillColor(gray: 0.65, alpha: 1.0)
                    ctx.fillEllipse(in: CGRect(x: bridge.x - fw * 0.14, y: bridge.y - ry * 0.55, width: fw * 0.28, height: ry * 1.1))
                    ctx.setFillColor(gray: 1.0, alpha: 1.0)
                }
            }
        }

        let gChannel = renderGrayscaleChannel(size: size, blurSigma: 7.0 * blurScale) { ctx, s in
            for face in faces {
                let pairs: [(NormalizedPolygon, NormalizedPolygon)] = [
                    (face.leftEye, face.leftEyebrow),
                    (face.rightEye, face.rightEyebrow)
                ]
                for (eye, brow) in pairs where eye.points.count >= 4 {
                    let eyeBox = eye.boundingBox
                    let browY = brow.points.map(\.y).max() ?? (eyeBox.minY - eyeBox.height * 0.8)
                    let centerX = eyeBox.midX * s.width
                    let topY = ((eyeBox.minY + browY) * 0.5) * s.height
                    let rx = eyeBox.width * s.width * 0.68
                    let ry = max(eyeBox.height * s.height * 0.65, abs(eyeBox.minY * s.height - topY) * 1.25)

                    ctx.setFillColor(gray: 1.0, alpha: 1.0)
                    ctx.fillEllipse(in: CGRect(x: centerX - rx, y: topY - ry * 0.45, width: rx * 2, height: ry * 1.3))

                    ctx.setFillColor(gray: 0.0, alpha: 1.0)
                    self.addSmoothClosedPath(points: eye.points, in: ctx, size: s)
                    ctx.fillPath()
                }
            }
        }

        let bChannel = renderGrayscaleChannel(size: size, blurSigma: 8.5 * blurScale) { ctx, s in
            for face in faces {
                for eye in [face.leftEye, face.rightEye] where eye.points.count >= 4 {
                    let box = eye.boundingBox
                    let cx = box.midX * s.width
                    let cy = (box.maxY + box.height * 0.55) * s.height
                    let rx = box.width * s.width * 0.62
                    let ry = box.height * s.height * 0.65

                    ctx.setFillColor(gray: 1.0, alpha: 1.0)
                    ctx.fillEllipse(in: CGRect(x: cx - rx, y: cy - ry * 0.5, width: rx * 2, height: ry * 1.25))

                    ctx.setFillColor(gray: 0.0, alpha: 1.0)
                    self.addSmoothClosedPath(points: eye.points, in: ctx, size: s)
                    ctx.fillPath()
                }
            }
        }

        let aChannel = renderGrayscaleChannel(size: size, blurSigma: 14.0 * blurScale) { ctx, s in
            ctx.setFillColor(gray: 0.5, alpha: 1.0)
            ctx.fill(CGRect(origin: .zero, size: s))

            for face in faces {
                let fw = face.boundingBox.width * s.width
                let fh = face.boundingBox.height * s.height
                let leftEye = face.leftEye.centroid
                let rightEye = face.rightEye.centroid
                let mouth = face.outerLips.centroid

                ctx.setFillColor(gray: 0.08, alpha: 1.0)
                if !face.leftEye.points.isEmpty && !face.outerLips.points.isEmpty {
                    let leftHollow = CGPoint(
                        x: (face.boundingBox.minX + face.boundingBox.width * 0.14) * s.width,
                        y: (leftEye.y * 0.35 + mouth.y * 0.65) * s.height
                    )
                    let rightHollow = CGPoint(
                        x: (face.boundingBox.maxX - face.boundingBox.width * 0.14) * s.width,
                        y: (rightEye.y * 0.35 + mouth.y * 0.65) * s.height
                    )
                    ctx.fillEllipse(in: CGRect(x: leftHollow.x - fw * 0.10, y: leftHollow.y - fh * 0.14, width: fw * 0.20, height: fh * 0.28))
                    ctx.fillEllipse(in: CGRect(x: rightHollow.x - fw * 0.10, y: rightHollow.y - fh * 0.14, width: fw * 0.20, height: fh * 0.28))
                }

                ctx.setFillColor(gray: 0.96, alpha: 1.0)
                if face.noseCrest.points.count >= 2 {
                    ctx.setStrokeColor(gray: 0.96, alpha: 1.0)
                    ctx.setLineWidth(max(3.0, fw * 0.065))
                    ctx.setLineCap(.round)
                    ctx.beginPath()
                    let pts = face.noseCrest.points.map { CGPoint(x: $0.x * s.width, y: $0.y * s.height) }
                    ctx.move(to: pts[0])
                    for p in pts.dropFirst() { ctx.addLine(to: p) }
                    ctx.strokePath()
                }
                let foreheadC = face.estimatedForehead.centroid
                if !face.estimatedForehead.points.isEmpty {
                    ctx.fillEllipse(in: CGRect(
                        x: foreheadC.x * s.width - fw * 0.15,
                        y: foreheadC.y * s.height - fh * 0.07,
                        width: fw * 0.30,
                        height: fh * 0.14
                    ))
                }
                if !face.outerLips.points.isEmpty {
                    let chinY = (mouth.y + face.boundingBox.height * 0.16) * s.height
                    ctx.fillEllipse(in: CGRect(
                        x: mouth.x * s.width - fw * 0.08,
                        y: chinY - fh * 0.045,
                        width: fw * 0.16,
                        height: fh * 0.09
                    ))
                }
            }
        }

        return packRGBA(r: rChannel, g: gChannel, b: bChannel, a: aChannel, size: size)
    }

    /// Packs R=Eye interior (sclera+iris), G=Eyebrows, B=Upper Eyeliner line, A=255.
    private func renderEyeDetailMask(faces: [DetectedFaceGeometry], size: CGSize) -> CGImage? {
        let blurScale = Double(min(size.width, size.height)) / 512.0

        let rChannel = renderGrayscaleChannel(size: size, blurSigma: 1.2 * blurScale) { ctx, s in
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            for face in faces {
                for eye in [face.leftEye, face.rightEye] where eye.points.count >= 3 {
                    self.addSmoothClosedPath(points: eye.points, in: ctx, size: s)
                    ctx.fillPath()
                }
            }
        }

        let gChannel = renderGrayscaleChannel(size: size, blurSigma: 2.2 * blurScale) { ctx, s in
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            for face in faces {
                for brow in [face.leftEyebrow, face.rightEyebrow] where brow.points.count >= 3 {
                    self.addSmoothClosedPath(points: brow.points, in: ctx, size: s)
                    ctx.fillPath()
                }
            }
        }

        let bChannel = renderGrayscaleChannel(size: size, blurSigma: 1.4 * blurScale) { ctx, s in
            ctx.setStrokeColor(gray: 1.0, alpha: 1.0)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for face in faces {
                let lw = max(1.8, face.boundingBox.width * s.width * 0.014)
                ctx.setLineWidth(lw)
                for eye in [face.leftEye, face.rightEye] where eye.points.count >= 4 {
                    let midY = eye.centroid.y
                    let upperPts = eye.points
                        .filter { $0.y <= midY + eye.boundingBox.height * 0.12 }
                        .sorted { $0.x < $1.x }
                        .map { CGPoint(x: $0.x * s.width, y: $0.y * s.height - lw * 0.35) }
                    guard upperPts.count >= 2 else { continue }
                    ctx.beginPath()
                    ctx.move(to: upperPts[0])
                    for p in upperPts.dropFirst() { ctx.addLine(to: p) }
                    ctx.strokePath()
                }
            }
        }

        let aChannel = [UInt8](repeating: 255, count: Int(size.width) * Int(size.height))
        return packRGBA(r: rChannel, g: gChannel, b: bChannel, a: aChannel, size: size)
    }
}
