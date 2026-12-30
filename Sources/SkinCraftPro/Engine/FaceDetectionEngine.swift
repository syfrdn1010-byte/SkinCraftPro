import Foundation
import Vision
import CoreImage
import CoreGraphics
import CoreVideo
import simd

/// Runs Apple Vision face landmark & person segmentation on Apple Neural Engine,
/// computes adaptive skin chromaticity from the subject's cheeks & forehead,
/// and rasterizes smooth multi-channel anatomy & makeup zone masks for Metal shaders.
public final class FaceDetectionEngine: @unchecked Sendable {
    private let ciContext: CIContext

    public init(ciContext: CIContext = CIContext(options: [.useSoftwareRenderer: false])) {
        self.ciContext = ciContext
    }

    /// Full analysis pipeline: Face landmarks + Person segmentation + Adaptive skin sampling + Mask generation.
    public func analyze(image: CGImage, blushStyle: BlushStyle = .naturalApple) async throws -> FaceAnalysisResult {
        let startTime = CFAbsoluteTimeGetCurrent()

        let (faces, personMask) = try await Task.detached(priority: .userInitiated) { [ciContext] () -> ([DetectedFaceGeometry], CGImage?) in
            let handler = VNImageRequestHandler(cgImage: image, options: [:])

            let faceRequest = VNDetectFaceLandmarksRequest()
            faceRequest.revision = VNDetectFaceLandmarksRequestRevision3
            faceRequest.constellation = .constellation76Points

            let personRequest = VNGeneratePersonSegmentationRequest()
            personRequest.qualityLevel = .accurate
            personRequest.outputPixelFormat = kCVPixelFormatType_OneComponent8

            try handler.perform([faceRequest, personRequest])

            let observations = faceRequest.results ?? []
            let detectedFaces: [DetectedFaceGeometry] = observations.map { obs in
                Self.extractGeometry(from: obs)
            }

            var personCG: CGImage?
            if let maskBuffer = personRequest.results?.first?.pixelBuffer {
                let ciMask = CIImage(cvPixelBuffer: maskBuffer)
                let scaleX = CGFloat(image.width) / ciMask.extent.width
                let scaleY = CGFloat(image.height) / ciMask.extent.height
                let scaled = ciMask.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
                personCG = ciContext.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }

            return (detectedFaces, personCG)
        }.value

        let skinProfile = sampleAdaptiveSkinProfile(from: image, faces: faces)
        let maskSize = computeMaskResolution(for: image)

        let anatomyMask = renderAnatomyMask(faces: faces, size: maskSize)
        let makeupMask = renderMakeupZoneMask(faces: faces, size: maskSize, blushStyle: blushStyle)
        let eyeDetailMask = renderEyeDetailMask(faces: faces, size: maskSize)

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0

        return FaceAnalysisResult(
            faces: faces,
            skinProfile: skinProfile,
            anatomyMaskImage: anatomyMask,
            makeupZoneMaskImage: makeupMask,
            personMaskImage: personMask,
            eyeDetailMaskImage: eyeDetailMask,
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
        // Convert Vision bottom-left box to top-left normalized box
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

    // MARK: - Adaptive Skin Chromaticity Sampling (Cheeks & Forehead)

    private func sampleAdaptiveSkinProfile(from image: CGImage, faces: [DetectedFaceGeometry]) -> AdaptiveSkinProfile {
        guard !faces.isEmpty else { return .universalFallback }

        // Downscale to <= 512px for rapid CPU pixel sampling
        let maxSide = 512
        let scale = min(1.0, Double(maxSide) / Double(max(image.width, image.height)))
        let w = max(16, Int(Double(image.width) * scale))
        let h = max(16, Int(Double(image.height) * scale))

        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .universalFallback
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        var ycbcrSamples: [SIMD3<Float>] = []
        var rgbSamples: [SIMD3<Float>] = []

        func samplePatch(center: CGPoint, radiusNorm: CGFloat) {
            let cx = Int(center.x * CGFloat(w))
            let cy = Int(center.y * CGFloat(h))
            let rad = max(2, Int(radiusNorm * CGFloat(min(w, h))))

            for dy in -rad...rad {
                for dx in -rad...rad where dx * dx + dy * dy <= rad * rad {
                    let px = cx + dx
                    let py = cy + dy
                    guard px >= 0, px < w, py >= 0, py < h else { continue }
                    let idx = (py * w + px) * 4
                    let r = Float(pixels[idx]) / 255.0
                    let g = Float(pixels[idx + 1]) / 255.0
                    let b = Float(pixels[idx + 2]) / 255.0

                    // Standard BT.601 YCbCr normalized to [0..1] (matches Metal shader)
                    let y  = 0.299 * r + 0.587 * g + 0.114 * b
                    let cb = 0.5 - 0.168736 * r - 0.331264 * g + 0.5 * b
                    let cr = 0.5 + 0.5 * r - 0.418688 * g - 0.081312 * b

                    // Reject deep shadows, specular highlights, and extreme non-skin chroma outliers
                    if y > 0.12 && y < 0.94 && cb > 0.28 && cb < 0.54 && cr > 0.50 && cr < 0.74 {
                        ycbcrSamples.append(SIMD3<Float>(y, cb, cr))
                        rgbSamples.append(SIMD3<Float>(r, g, b))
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
            let patchRadius = faceW * 0.075

            // Left cheek (below left eye, outside nose)
            if !face.leftEye.points.isEmpty && !face.outerLips.points.isEmpty {
                let leftCheek = CGPoint(
                    x: leftEyeC.x * 0.72 + noseC.x * 0.28 - faceW * 0.05,
                    y: leftEyeC.y * 0.50 + mouthC.y * 0.50
                )
                samplePatch(center: leftCheek, radiusNorm: patchRadius)

                let rightCheek = CGPoint(
                    x: rightEyeC.x * 0.72 + noseC.x * 0.28 + faceW * 0.05,
                    y: rightEyeC.y * 0.50 + mouthC.y * 0.50
                )
                samplePatch(center: rightCheek, radiusNorm: patchRadius)
            }

            // Forehead center
            let forehead = face.estimatedForehead
            if !forehead.points.isEmpty {
                samplePatch(center: forehead.centroid, radiusNorm: patchRadius * 0.85)
            }
        }

        guard ycbcrSamples.count >= 16 else {
            return .universalFallback
        }

        // Compute robust trimmed mean (drop extreme 10% luminance tails to ignore blemishes/speculars)
        let sortedIndices = ycbcrSamples.indices.sorted { ycbcrSamples[$0].x < ycbcrSamples[$1].x }
        let trim = max(1, sortedIndices.count / 10)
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
        let stdYCbCr = SIMD3<Float>(
            max(0.14, min(0.32, sqrt(variance.x / count) * 2.2)),
            max(0.032, min(0.095, sqrt(variance.y / count) * 2.4)),
            max(0.035, min(0.105, sqrt(variance.z / count) * 2.4))
        )

        return AdaptiveSkinProfile(meanYCbCr: meanYCbCr, stdYCbCr: stdYCbCr, meanRGB: meanRGB)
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
        // Use non-premultiplied last so alpha channel stores independent mask data without premultiplying RGB!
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

        // R: Face skin region (full face oval)
        let rChannel = renderGrayscaleChannel(size: size, blurSigma: 7.0 * blurScale) { ctx, s in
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

        // G: Lips mask (outer lips filled white, inner open mouth punched out black)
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

        // B: Eyes + Eyebrows + nostrils exclusion
        let bChannel = renderGrayscaleChannel(size: size, blurSigma: 3.0 * blurScale) { ctx, s in
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            for face in faces {
                for poly in [face.leftEye, face.rightEye, face.leftEyebrow, face.rightEyebrow] {
                    if poly.points.count >= 3 {
                        self.addSmoothClosedPath(points: poly.points, in: ctx, size: s)
                        ctx.fillPath()
                    }
                }
                // Slight expansion stroke for eyelashes & brow edges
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

        // A: Inner mouth / teeth whitening mask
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

        // R: Cheek Blush Zone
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

        // G: Eyeshadow Zone (soft arc above upper eyelid, below eyebrow)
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

                    // Punch out the eye interior so eyeshadow sits on eyelid skin only
                    ctx.setFillColor(gray: 0.0, alpha: 1.0)
                    self.addSmoothClosedPath(points: eye.points, in: ctx, size: s)
                    ctx.fillPath()
                }
            }
        }

        // B: Under-Eye Dark Circle Crescent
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

                    // Keep eye itself untouched
                    ctx.setFillColor(gray: 0.0, alpha: 1.0)
                    self.addSmoothClosedPath(points: eye.points, in: ctx, size: s)
                    ctx.fillPath()
                }
            }
        }

        // A: Contour (< 0.5) & Highlight (> 0.5) sculpting map; neutral = 0.5 (128)
        let aChannel = renderGrayscaleChannel(size: size, blurSigma: 14.0 * blurScale) { ctx, s in
            ctx.setFillColor(gray: 0.5, alpha: 1.0)
            ctx.fill(CGRect(origin: .zero, size: s))

            for face in faces {
                let fw = face.boundingBox.width * s.width
                let fh = face.boundingBox.height * s.height
                let leftEye = face.leftEye.centroid
                let rightEye = face.rightEye.centroid
                let mouth = face.outerLips.centroid

                // CONTOUR (darker -> < 0.5): cheek hollows & jaw edges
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

                // HIGHLIGHT (brighter -> > 0.5): nose bridge, center forehead, upper cheekbones, chin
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
                // Chin highlight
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

        // Upper lash line (upper half of eye contour)
        let bChannel = renderGrayscaleChannel(size: size, blurSigma: 1.4 * blurScale) { ctx, s in
            ctx.setStrokeColor(gray: 1.0, alpha: 1.0)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for face in faces {
                let lw = max(1.8, face.boundingBox.width * s.width * 0.014)
                ctx.setLineWidth(lw)
                for eye in [face.leftEye, face.rightEye] where eye.points.count >= 4 {
                    let midY = eye.centroid.y
                    // Upper eyelid points have smaller Y in top-left coordinates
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
