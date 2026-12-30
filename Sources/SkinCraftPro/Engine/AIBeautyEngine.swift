import Foundation
import CoreGraphics
import simd

/// Objective skin & lighting diagnostics measured directly from Apple Vision facial zones.
public struct AIBeautyDiagnostics: Equatable, Sendable {
    public var skinQualityScore: Int           // 0...100 overall portrait skin score
    public var acneSeverity: Float             // 0...1 measured local redness/dark blemish density
    public var oilShineLevel: Float            // 0...1 specular glare on T-zone (forehead/nose)
    public var rednessLevel: Float             // 0...1 facial erythema/redness
    public var darkCircleLevel: Float          // 0...1 under-eye luminance drop vs upper cheek
    public var toneUnevenness: Float           // 0...1 chroma variance across cheeks & forehead
    public var faceLuminance: Float            // 0...1 average facial brightness
    public var lightAsymmetry: Float           // -1...1 (left darker vs right darker)
    public var summaryNote: String

    public static let empty = AIBeautyDiagnostics(
        skinQualityScore: 80,
        acneSeverity: 0.25,
        oilShineLevel: 0.20,
        rednessLevel: 0.18,
        darkCircleLevel: 0.25,
        toneUnevenness: 0.25,
        faceLuminance: 0.55,
        lightAsymmetry: 0.0,
        summaryNote: "Buka foto wajah untuk menjalankan analisis AI Beauty."
    )
}

/// On-device Apple Silicon AI Portrait Analyzer & Adaptive Beauty Recommender.
/// Analyzes facial zones from Apple Vision 76-point landmarks to measure acne, oil shine,
/// dark circles, redness, tone unevenness, and lighting balance, then computes optimal
/// retouching, makeup, face sculpt, and studio relighting parameters.
public final class AIBeautyEngine: Sendable {
    public init() {}

    /// Runs rapid multi-zone skin & lighting diagnostics on the detected primary face.
    public func diagnose(image: CGImage, analysis: FaceAnalysisResult) -> AIBeautyDiagnostics {
        guard let face = analysis.faces.first else {
            return AIBeautyDiagnostics(
                skinQualityScore: 76,
                acneSeverity: 0.30,
                oilShineLevel: 0.25,
                rednessLevel: 0.20,
                darkCircleLevel: 0.20,
                toneUnevenness: 0.30,
                faceLuminance: 0.52,
                lightAsymmetry: 0.0,
                summaryNote: "Wajah frontal tidak terdeteksi — AI Beauty siap dengan kalibrasi standar."
            )
        }

        // Downscale to <= 512px for rapid CPU pixel diagnostics (< 6ms on Apple Silicon)
        let maxSide = 512
        let scale = min(1.0, Double(maxSide) / Double(max(image.width, image.height)))
        let w = max(32, Int((Double(image.width) * scale).rounded()))
        let h = max(32, Int((Double(image.height) * scale).rounded()))

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .empty
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        func rgbAt(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let idx = (y * w + x) * 4
            return SIMD3<Float>(
                Float(rgba[idx]) / 255.0,
                Float(rgba[idx + 1]) / 255.0,
                Float(rgba[idx + 2]) / 255.0
            )
        }

        func luma(_ c: SIMD3<Float>) -> Float {
            0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
        }

        func collectPixels(center: CGPoint, radiusNorm: CGFloat) -> [SIMD3<Float>] {
            let cx = Int(center.x * CGFloat(w))
            let cy = Int(center.y * CGFloat(h))
            let rad = max(2, Int(radiusNorm * CGFloat(min(w, h))))
            var result: [SIMD3<Float>] = []
            result.reserveCapacity((rad * 2 + 1) * (rad * 2 + 1))
            for dy in -rad...rad {
                for dx in -rad...rad where dx * dx + dy * dy <= rad * rad {
                    let px = cx + dx, py = cy + dy
                    guard px >= 0, px < w, py >= 0, py < h else { continue }
                    result.append(rgbAt(px, py))
                }
            }
            return result
        }

        let fw = face.boundingBox.width
        let leftEyeC = face.leftEye.centroid
        let rightEyeC = face.rightEye.centroid
        let mouthC = face.outerLips.centroid
        let noseC = face.nose.centroid

        let leftCheekCenter = CGPoint(
            x: leftEyeC.x * 0.72 + noseC.x * 0.28 - fw * 0.04,
            y: leftEyeC.y * 0.48 + mouthC.y * 0.52
        )
        let rightCheekCenter = CGPoint(
            x: rightEyeC.x * 0.72 + noseC.x * 0.28 + fw * 0.04,
            y: rightEyeC.y * 0.48 + mouthC.y * 0.52
        )
        let foreheadCenter = face.estimatedForehead.points.isEmpty
            ? CGPoint(x: face.boundingBox.midX, y: max(0.05, face.boundingBox.minY + face.boundingBox.height * 0.12))
            : face.estimatedForehead.centroid

        let leftCheekPx = collectPixels(center: leftCheekCenter, radiusNorm: fw * 0.085)
        let rightCheekPx = collectPixels(center: rightCheekCenter, radiusNorm: fw * 0.085)
        let foreheadPx = collectPixels(center: foreheadCenter, radiusNorm: fw * 0.08)
        let nosePx = collectPixels(center: noseC, radiusNorm: fw * 0.055)

        let leftUnderEyeCenter = CGPoint(
            x: face.leftEye.boundingBox.midX,
            y: face.leftEye.boundingBox.maxY + face.leftEye.boundingBox.height * 0.60
        )
        let rightUnderEyeCenter = CGPoint(
            x: face.rightEye.boundingBox.midX,
            y: face.rightEye.boundingBox.maxY + face.rightEye.boundingBox.height * 0.60
        )
        let underEyePx = collectPixels(center: leftUnderEyeCenter, radiusNorm: fw * 0.045)
                       + collectPixels(center: rightUnderEyeCenter, radiusNorm: fw * 0.045)

        let allSkinPx = leftCheekPx + rightCheekPx + foreheadPx
        guard !allSkinPx.isEmpty else { return .empty }

        let meanRGB = allSkinPx.reduce(SIMD3<Float>(repeating: 0), +) / Float(allSkinPx.count)
        let meanLuma = luma(meanRGB)
        let meanRedExcess = meanRGB.x - (meanRGB.y * 0.62 + meanRGB.z * 0.38)

        // 1. Acne / Blemish density (outliers with local redness spike or dark pit vs cheek mean)
        var blemishHits = 0
        var rednessSum: Float = 0
        var chromaVarSum: Float = 0

        for px in allSkinPx {
            let l = luma(px)
            let redEx = px.x - (px.y * 0.62 + px.z * 0.38)
            rednessSum += max(0, px.x - max(px.y, px.z) * 1.08)
            let diff = px - meanRGB
            chromaVarSum += simd_length(diff)

            if (redEx - meanRedExcess > 0.055) || (meanLuma - l > 0.115 && redEx > meanRedExcess * 0.7) {
                blemishHits += 1
            }
        }
        let acneSeverity = clamp01(Float(blemishHits) / Float(allSkinPx.count) * 4.8)
        let rednessLevel = clamp01((rednessSum / Float(allSkinPx.count)) * 5.2)
        let toneUnevenness = clamp01((chromaVarSum / Float(allSkinPx.count)) * 5.5)

        // 2. T-Zone Oil / Specular Shine
        let tZonePx = foreheadPx + nosePx
        var shineHits = 0
        for px in tZonePx {
            let l = luma(px)
            let maxC = max(px.x, max(px.y, px.z))
            let minC = min(px.x, min(px.y, px.z))
            let sat = maxC > 0.001 ? (maxC - minC) / maxC : 0
            if l > 0.74 && sat < 0.34 {
                shineHits += 1
            }
        }
        let oilShineLevel = tZonePx.isEmpty ? 0.2 : clamp01(Float(shineHits) / Float(tZonePx.count) * 3.8)

        // 3. Under-Eye Dark Circles (compare under-eye luminance vs cheek luminance)
        let cheekLuma = (leftCheekPx + rightCheekPx).isEmpty
            ? meanLuma
            : (leftCheekPx + rightCheekPx).map(luma).reduce(0, +) / Float(leftCheekPx.count + rightCheekPx.count)
        let underEyeLuma = underEyePx.isEmpty
            ? cheekLuma
            : underEyePx.map(luma).reduce(0, +) / Float(underEyePx.count)
        let darkCircleLevel = clamp01((cheekLuma - underEyeLuma) * 5.8)

        // 4. Left-Right Lighting Asymmetry
        let leftLuma = leftCheekPx.isEmpty ? meanLuma : leftCheekPx.map(luma).reduce(0, +) / Float(leftCheekPx.count)
        let rightLuma = rightCheekPx.isEmpty ? meanLuma : rightCheekPx.map(luma).reduce(0, +) / Float(rightCheekPx.count)
        let lightAsymmetry = max(-1.0, min(1.0, (rightLuma - leftLuma) * 3.5))

        // Composite Portrait Skin Score (0..100)
        let penalty = acneSeverity * 24 + oilShineLevel * 14 + rednessLevel * 15 + darkCircleLevel * 16 + toneUnevenness * 16
        let score = max(42, min(98, Int((96.0 - penalty).rounded())))

        // Build concise Indonesian diagnostic summary
        var notes: [String] = []
        if acneSeverity > 0.32 { notes.append("noda/jerawat") }
        if oilShineLevel > 0.30 { notes.append("kilap minyak T-zone") }
        if darkCircleLevel > 0.28 { notes.append("bayangan bawah mata") }
        if rednessLevel > 0.30 { notes.append("kemerahan kulit") }
        if meanLuma < 0.42 { notes.append("pencahayaan wajah redup") }
        let summaryNote: String
        if notes.isEmpty {
            summaryNote = "Kondisi kulit sangat baik — AI Beauty menerapkan polesan halus & natural glow."
        } else {
            summaryNote = "AI mendeteksi \(notes.joined(separator: ", ")) — parameter otomatis dioptimalkan."
        }

        return AIBeautyDiagnostics(
            skinQualityScore: score,
            acneSeverity: acneSeverity,
            oilShineLevel: oilShineLevel,
            rednessLevel: rednessLevel,
            darkCircleLevel: darkCircleLevel,
            toneUnevenness: toneUnevenness,
            faceLuminance: meanLuma,
            lightAsymmetry: lightAsymmetry,
            summaryNote: summaryNote
        )
    }

    /// Generates intelligent, portrait-adaptive retouching, makeup, face sculpt, and lighting settings.
    public func applyAIBeauty(
        to base: RetouchSettings,
        diagnostics d: AIBeautyDiagnostics,
        style: AIBeautyStyle,
        strength: Float
    ) -> RetouchSettings {
        var s = base
        let k = clamp01(strength)

        // Preserve user's skin mask scope & manual heal spots while activating smart skin repair
        s.aiBeauty.enabled = true
        s.aiBeauty.style = style
        s.aiBeauty.masterStrength = k
        s.aiBeauty.radianceEnabled = true

        // 1. Adaptive Skin Smoothing & Imperfection Repair
        s.smoothing.textureSmoothingEnabled = true
        s.smoothing.imperfectionRepairEnabled = true

        let baseSmooth: Float = {
            switch style {
            case .naturalAI: return 0.34 + d.toneUnevenness * 0.26
            case .koreanGlass: return 0.48 + d.toneUnevenness * 0.25
            case .studioEditorial: return 0.56 + d.toneUnevenness * 0.28
            case .bridalGlam: return 0.46 + d.toneUnevenness * 0.24
            }
        }()

        s.smoothing.overallSmoothness = clamp01(baseSmooth * k)
        s.smoothing.fineTexture = clamp01((baseSmooth * 0.78) * k)
        s.smoothing.mediumDefects = clamp01((0.36 + d.acneSeverity * 0.42 + d.toneUnevenness * 0.20) * k)
        s.smoothing.largeUnevenness = clamp01((0.24 + d.toneUnevenness * 0.36) * k)
        s.smoothing.preservePores = style == .naturalAI ? 0.84 : (style == .koreanGlass ? 0.68 : 0.74)

        s.smoothing.deShine = clamp01((0.18 + d.oilShineLevel * 0.68 + (style == .studioEditorial ? 0.16 : 0.0)) * k)
        s.smoothing.reduceRedness = clamp01((0.14 + d.rednessLevel * 0.66) * k)
        s.smoothing.underEyeBrighten = clamp01((0.22 + d.darkCircleLevel * 0.64) * k)
        s.smoothing.wrinkleSoften = clamp01((style == .naturalAI ? 0.16 : 0.26) * k)

        // 2. Adaptive Auto Acne Removal
        s.blemish.autoAcneEnabled = true
        s.blemish.autoAcneRemoval = clamp01((0.30 + d.acneSeverity * 0.64) * k)
        s.blemish.spotSensitivity = clamp01(0.48 + d.acneSeverity * 0.30)
        s.blemish.rednessFocus = clamp01(0.55 + d.rednessLevel * 0.32)

        // 3. Adaptive Skin Tone & Studio Relighting
        s.skinTone.harmonizationEnabled = true
        s.skinTone.colorBalanceEnabled = true
        s.skinTone.evenSkinTone = clamp01((0.28 + d.toneUnevenness * 0.46) * k)

        let exposureLift = max(0, (0.56 - d.faceLuminance) * 0.55)
        switch style {
        case .naturalAI:
            s.skinTone.brightness = clampSigned(exposureLift * k)
            s.skinTone.warmth = 0.02 * k
            s.skinTone.rosyGlow = 0.12 * k
            s.skinTone.tanBronze = 0.0

            s.makeup.lipsEnabled = false
            s.makeup.blushEnabled = false
            s.makeup.eyesEnabled = true
            s.makeup.sculptEnabled = true
            s.makeup.eyeBrighten = 0.28 * k
            s.makeup.irisClarity = 0.24 * k
            s.makeup.eyebrowEnhance = 0.16 * k
            s.makeup.teethWhitening = 0.24 * k
            s.makeup.contourIntensity = 0.08 * k
            s.makeup.highlightIntensity = 0.14 * k

            s.aiBeauty.faceReshapeEnabled = false
            s.aiBeauty.slimFace = 0.12 * k
            s.aiBeauty.eyeEnlarge = 0.08 * k
            s.aiBeauty.noseSlim = 0.08 * k
            s.aiBeauty.chinSculpt = 0.06 * k
            s.aiBeauty.smileLift = 0.06 * k
            s.aiBeauty.studioRelight = clamp01((0.22 + exposureLift * 0.9) * k)
            s.aiBeauty.glassSkinGlow = 0.16 * k
            s.aiBeauty.smartDetailClarity = 0.26 * k

        case .koreanGlass:
            s.skinTone.brightness = clampSigned((0.08 + exposureLift) * k)
            s.skinTone.warmth = -0.04 * k
            s.skinTone.rosyGlow = 0.22 * k
            s.skinTone.tanBronze = 0.0

            s.makeup.lipsEnabled = true
            s.makeup.lipColor = .lipNaturalRose
            s.makeup.lipIntensity = 0.30 * k
            s.makeup.lipGloss = 0.42 * k
            s.makeup.lipSmoothing = 0.30 * k

            s.makeup.blushEnabled = true
            s.makeup.blushStyle = .naturalApple
            s.makeup.blushColor = .blushSoftRose
            s.makeup.blushIntensity = 0.22 * k

            s.makeup.eyesEnabled = true
            s.makeup.eyeBrighten = 0.38 * k
            s.makeup.irisClarity = 0.32 * k
            s.makeup.eyeshadowIntensity = 0.14 * k
            s.makeup.eyeshadowColor = .shadowRoseGold
            s.makeup.eyelinerIntensity = 0.14 * k
            s.makeup.eyebrowEnhance = 0.18 * k

            s.makeup.sculptEnabled = true
            s.makeup.teethWhitening = 0.30 * k
            s.makeup.contourIntensity = 0.12 * k
            s.makeup.highlightIntensity = 0.32 * k

            s.aiBeauty.faceReshapeEnabled = true
            s.aiBeauty.slimFace = 0.24 * k
            s.aiBeauty.eyeEnlarge = 0.18 * k
            s.aiBeauty.noseSlim = 0.14 * k
            s.aiBeauty.chinSculpt = 0.16 * k
            s.aiBeauty.smileLift = 0.14 * k
            s.aiBeauty.studioRelight = clamp01((0.34 + exposureLift) * k)
            s.aiBeauty.glassSkinGlow = 0.48 * k
            s.aiBeauty.smartDetailClarity = 0.30 * k

        case .studioEditorial:
            s.skinTone.brightness = clampSigned((0.04 + exposureLift) * k)
            s.skinTone.contrast = 0.08 * k
            s.skinTone.warmth = 0.04 * k
            s.skinTone.rosyGlow = 0.14 * k

            s.makeup.lipsEnabled = true
            s.makeup.lipColor = .lipBerryPlum
            s.makeup.lipIntensity = 0.36 * k
            s.makeup.lipGloss = 0.24 * k

            s.makeup.blushEnabled = true
            s.makeup.blushStyle = .sculptedCheek
            s.makeup.blushColor = .blushTerracotta
            s.makeup.blushIntensity = 0.26 * k

            s.makeup.eyesEnabled = true
            s.makeup.eyeBrighten = 0.40 * k
            s.makeup.irisClarity = 0.42 * k
            s.makeup.eyeshadowIntensity = 0.26 * k
            s.makeup.eyeshadowColor = .shadowSmokyTaupe
            s.makeup.eyelinerIntensity = 0.28 * k
            s.makeup.eyebrowEnhance = 0.30 * k

            s.makeup.sculptEnabled = true
            s.makeup.teethWhitening = 0.32 * k
            s.makeup.contourIntensity = 0.32 * k
            s.makeup.highlightIntensity = 0.34 * k

            s.aiBeauty.faceReshapeEnabled = true
            s.aiBeauty.slimFace = 0.20 * k
            s.aiBeauty.eyeEnlarge = 0.12 * k
            s.aiBeauty.noseSlim = 0.16 * k
            s.aiBeauty.chinSculpt = 0.12 * k
            s.aiBeauty.smileLift = 0.08 * k
            s.aiBeauty.studioRelight = clamp01((0.40 + exposureLift) * k)
            s.aiBeauty.glassSkinGlow = 0.24 * k
            s.aiBeauty.smartDetailClarity = 0.42 * k

        case .bridalGlam:
            s.skinTone.brightness = clampSigned((0.06 + exposureLift) * k)
            s.skinTone.warmth = 0.09 * k
            s.skinTone.rosyGlow = 0.24 * k

            s.makeup.lipsEnabled = true
            s.makeup.lipColor = .lipNudePink
            s.makeup.lipIntensity = 0.38 * k
            s.makeup.lipGloss = 0.34 * k
            s.makeup.lipSmoothing = 0.28 * k

            s.makeup.blushEnabled = true
            s.makeup.blushStyle = .naturalApple
            s.makeup.blushColor = .blushWarmPeach
            s.makeup.blushIntensity = 0.28 * k

            s.makeup.eyesEnabled = true
            s.makeup.eyeBrighten = 0.38 * k
            s.makeup.irisClarity = 0.34 * k
            s.makeup.eyeshadowIntensity = 0.24 * k
            s.makeup.eyeshadowColor = .shadowChampagne
            s.makeup.eyelinerIntensity = 0.24 * k
            s.makeup.eyebrowEnhance = 0.24 * k

            s.makeup.sculptEnabled = true
            s.makeup.teethWhitening = 0.38 * k
            s.makeup.contourIntensity = 0.22 * k
            s.makeup.highlightIntensity = 0.30 * k

            s.aiBeauty.faceReshapeEnabled = true
            s.aiBeauty.slimFace = 0.18 * k
            s.aiBeauty.eyeEnlarge = 0.15 * k
            s.aiBeauty.noseSlim = 0.12 * k
            s.aiBeauty.chinSculpt = 0.12 * k
            s.aiBeauty.smileLift = 0.18 * k
            s.aiBeauty.studioRelight = clamp01((0.36 + exposureLift) * k)
            s.aiBeauty.glassSkinGlow = 0.36 * k
            s.aiBeauty.smartDetailClarity = 0.32 * k
        }

        return s
    }

    private func clamp01(_ x: Float) -> Float {
        max(0.0, min(1.0, x))
    }

    private func clampSigned(_ x: Float) -> Float {
        max(-1.0, min(1.0, x))
    }
}
