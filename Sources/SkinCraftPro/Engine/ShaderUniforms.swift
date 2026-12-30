import Foundation
import simd

/// Byte-aligned uniform structures shared identically with `SkinRetouchShaders.metal`.
/// Every field uses explicit SIMD/Float32 alignment to guarantee zero mismatch on Apple Silicon arm64.

public struct GPUSkinRetouchUniforms: Sendable {
    // Adaptive skin color profile from Vision sampling
    public var meanYCbCr: SIMD4<Float>          // xyz = mean YCbCr, w = hasFace (1.0 or 0.0)
    public var stdYCbCr: SIMD4<Float>           // xyz = std YCbCr, w = unused
    public var meanSkinRGB: SIMD4<Float>        // xyz = mean RGB, w = unused
    public var clothingYCbCr: SIMD4<Float>      // xyz = sampled clothing YCbCr, w = hasClothingSample
    public var hairYCbCr: SIMD4<Float>          // xyz = sampled hair YCbCr, w = hasHairSample

    // Skin mask parameters
    public var maskParams0: SIMD4<Float>        // x=autoEnabled, y=sensitivity, z=colorTolerance, w=feather
    public var maskParams1: SIMD4<Float>        // x=selectionScope (0=face,1=face+neck,2=face+body), y=excludeEyes, z=excludeLips, w=showOverlay
    public var maskParams2: SIMD4<Float>        // x=excludeHairAndClothing, y=edgeBarrierStrength, z=unused, w=unused
    public var maskOverlayOpacity: Float
    public var compareMode: Int32               // 0=edited, 1=split, 2=before
    public var splitPosition: Float             // 0..1
    public var manualSpotCount: Int32

    // Smoothing & skin repair parameters
    public var smoothParams0: SIMD4<Float>      // x=overall, y=fine, z=medium, w=large
    public var smoothParams1: SIMD4<Float>      // x=preservePores, y=deShine, z=reduceRedness, w=underEyeBrighten
    public var smoothParams2: SIMD4<Float>      // x=wrinkleSoften, y=autoAcne, z=spotSensitivity, w=acneSize
    public var acneRednessFocus: Float
    public var evenSkinTone: Float
    public var warmth: Float
    public var tint: Float

    // Skin tone adjustments
    public var toneParams0: SIMD4<Float>        // x=brightness, y=contrast, z=saturation, w=rosyGlow
    public var toneParams1: SIMD4<Float>        // x=tanBronze, y=unused, z=unused, w=unused

    // Makeup parameters
    public var lipColorAndIntensity: SIMD4<Float>       // rgb = lipColor, w = intensity
    public var lipFinish: SIMD4<Float>                  // x = lipGloss, y = lipSmoothing, z = teethWhitening, w = unused
    public var blushColorAndIntensity: SIMD4<Float>     // rgb = blushColor, w = blushIntensity
    public var eyeshadowColorAndIntensity: SIMD4<Float> // rgb = eyeshadowColor, w = eyeshadowIntensity
    public var eyeMakeupParams: SIMD4<Float>            // x=eyeBrighten, y=irisClarity, z=eyeliner, w=eyebrowEnhance
    public var sculptParams: SIMD4<Float>               // x=contour, y=highlight, z=blushSoftness, w=unused

    public init(
        settings: RetouchSettings,
        skinProfile: AdaptiveSkinProfile,
        hasFace: Bool,
        compareMode: CompareMode,
        splitPosition: Float,
        manualSpotCount: Int
    ) {
        self.meanYCbCr = SIMD4<Float>(skinProfile.meanYCbCr.x, skinProfile.meanYCbCr.y, skinProfile.meanYCbCr.z, hasFace ? 1.0 : 0.0)
        self.stdYCbCr = SIMD4<Float>(skinProfile.stdYCbCr.x, skinProfile.stdYCbCr.y, skinProfile.stdYCbCr.z, 0.0)
        self.meanSkinRGB = SIMD4<Float>(skinProfile.meanRGB.x, skinProfile.meanRGB.y, skinProfile.meanRGB.z, 0.0)
        self.clothingYCbCr = SIMD4<Float>(
            skinProfile.clothingYCbCr.x,
            skinProfile.clothingYCbCr.y,
            skinProfile.clothingYCbCr.z,
            skinProfile.hasClothingSample ? 1.0 : 0.0
        )
        self.hairYCbCr = SIMD4<Float>(
            skinProfile.hairYCbCr.x,
            skinProfile.hairYCbCr.y,
            skinProfile.hairYCbCr.z,
            skinProfile.hasHairSample ? 1.0 : 0.0
        )

        self.maskParams0 = SIMD4<Float>(
            settings.skinMask.autoDetectEnabled ? 1.0 : 0.0,
            settings.skinMask.sensitivity,
            settings.skinMask.colorTolerance,
            settings.skinMask.feather
        )
        let scopeCode: Float = {
            switch settings.skinMask.selectionScope {
            case .faceOnly: return 0.0
            case .faceAndNeck: return 1.0
            case .faceAndBody: return 2.0
            }
        }()
        self.maskParams1 = SIMD4<Float>(
            scopeCode,
            settings.skinMask.excludeEyesAndBrows ? 1.0 : 0.0,
            settings.skinMask.excludeLips ? 1.0 : 0.0,
            settings.skinMask.showMaskOverlay ? 1.0 : 0.0
        )
        self.maskParams2 = SIMD4<Float>(
            settings.skinMask.excludeHairAndClothing ? 1.0 : 0.0,
            settings.skinMask.edgeBarrierStrength,
            settings.skinMask.manualMaskEnabled ? 1.0 : 0.0,
            0.0
        )
        self.maskOverlayOpacity = settings.skinMask.overlayOpacity
        self.compareMode = {
            switch compareMode {
            case .edited: return 0
            case .splitVertical: return 1
            case .beforeOnly: return 2
            }
        }()
        self.splitPosition = splitPosition
        self.manualSpotCount = settings.blemish.manualSpotsEnabled ? Int32(min(manualSpotCount, 120)) : 0

        let texMul: Float = settings.smoothing.textureSmoothingEnabled ? 1.0 : 0.0
        let impMul: Float = settings.smoothing.imperfectionRepairEnabled ? 1.0 : 0.0
        let autoAcneMul: Float = settings.blemish.autoAcneEnabled ? 1.0 : 0.0
        let harmMul: Float = settings.skinTone.harmonizationEnabled ? 1.0 : 0.0
        let balMul: Float = settings.skinTone.colorBalanceEnabled ? 1.0 : 0.0

        self.smoothParams0 = SIMD4<Float>(
            settings.smoothing.overallSmoothness * texMul,
            settings.smoothing.fineTexture * texMul,
            settings.smoothing.mediumDefects * texMul,
            settings.smoothing.largeUnevenness * texMul
        )
        self.smoothParams1 = SIMD4<Float>(
            settings.smoothing.preservePores,
            settings.smoothing.deShine * impMul,
            settings.smoothing.reduceRedness * impMul,
            settings.smoothing.underEyeBrighten * impMul
        )
        self.smoothParams2 = SIMD4<Float>(
            settings.smoothing.wrinkleSoften * impMul,
            settings.blemish.autoAcneRemoval * autoAcneMul,
            settings.blemish.spotSensitivity,
            settings.blemish.acneSize
        )
        self.acneRednessFocus = settings.blemish.rednessFocus
        self.evenSkinTone = settings.skinTone.evenSkinTone * harmMul
        self.warmth = settings.skinTone.warmth * balMul
        self.tint = settings.skinTone.tint * balMul

        self.toneParams0 = SIMD4<Float>(
            settings.skinTone.brightness * balMul,
            settings.skinTone.contrast * balMul,
            settings.skinTone.saturation * balMul,
            settings.skinTone.rosyGlow * harmMul
        )
        self.toneParams1 = SIMD4<Float>(settings.skinTone.tanBronze * harmMul, 0, 0, 0)

        let lipMul: Float = settings.makeup.lipsEnabled ? 1.0 : 0.0
        let blushMul: Float = settings.makeup.blushEnabled ? 1.0 : 0.0
        let eyesMul: Float = settings.makeup.eyesEnabled ? 1.0 : 0.0
        let sculptMul: Float = settings.makeup.sculptEnabled ? 1.0 : 0.0

        self.lipColorAndIntensity = SIMD4<Float>(
            settings.makeup.lipColor.r,
            settings.makeup.lipColor.g,
            settings.makeup.lipColor.b,
            settings.makeup.lipIntensity * lipMul
        )
        self.lipFinish = SIMD4<Float>(
            settings.makeup.lipGloss * lipMul,
            settings.makeup.lipSmoothing * lipMul,
            settings.makeup.teethWhitening * sculptMul,
            0
        )
        self.blushColorAndIntensity = SIMD4<Float>(
            settings.makeup.blushColor.r,
            settings.makeup.blushColor.g,
            settings.makeup.blushColor.b,
            settings.makeup.blushIntensity * blushMul
        )
        self.eyeshadowColorAndIntensity = SIMD4<Float>(
            settings.makeup.eyeshadowColor.r,
            settings.makeup.eyeshadowColor.g,
            settings.makeup.eyeshadowColor.b,
            settings.makeup.eyeshadowIntensity * eyesMul
        )
        self.eyeMakeupParams = SIMD4<Float>(
            settings.makeup.eyeBrighten * eyesMul,
            settings.makeup.irisClarity * eyesMul,
            settings.makeup.eyelinerIntensity * eyesMul,
            settings.makeup.eyebrowEnhance * eyesMul
        )
        self.sculptParams = SIMD4<Float>(
            settings.makeup.contourIntensity * sculptMul,
            settings.makeup.highlightIntensity * sculptMul,
            settings.makeup.blushSoftness,
            0
        )
    }
}

public struct GPUHealSpot: Sendable {
    public var centerAndRadius: SIMD4<Float>    // x=cx, y=cy, z=radius, w=strength
    public var sourceOffset: SIMD4<Float>       // x=ox, y=oy, z=unused, w=unused

    public init(from spot: HealSpot) {
        self.centerAndRadius = SIMD4<Float>(spot.centerX, spot.centerY, spot.radius, spot.strength)
        self.sourceOffset = SIMD4<Float>(spot.sourceOffsetX, spot.sourceOffsetY, 0, 0)
    }
}

public struct GPUBilateralParams: Sendable {
    public var radius: Int32
    public var spatialSigma: Float
    public var rangeSigma: Float
    public var horizontal: Int32                // 1 = horizontal pass, 0 = vertical pass

    public init(radius: Int32, spatialSigma: Float, rangeSigma: Float, horizontal: Bool) {
        self.radius = radius
        self.spatialSigma = spatialSigma
        self.rangeSigma = rangeSigma
        self.horizontal = horizontal ? 1 : 0
    }
}

public struct GPUBrushStrokeParams: Sendable {
    public var center: SIMD2<Float>             // normalized [0..1]
    public var prevCenter: SIMD2<Float>         // normalized [0..1] for continuous stroke interpolation
    public var radius: Float                    // normalized relative to min(width, height)
    public var hardness: Float                  // 0..1
    public var opacity: Float                   // 0..1
    public var mode: Int32                      // 1 = add skin (+1.0), -1 = erase skin (0.0), 0 = reset to neutral (0.5)
}

/// Per-face normalized landmark anchors sent to Metal GPU for smooth AI Face Sculpt & Studio Relight.
public struct GPUFaceWarpAnchor: Sendable {
    public var faceCenterAndSize: SIMD4<Float>  // x=cx, y=cy, z=width, w=height
    public var leftEyeAndRadius: SIMD4<Float>   // x=lx, y=ly, z=eyeRadius, w=unused
    public var rightEyeAndChin: SIMD4<Float>    // x=rx, y=ry, z=chinX, w=chinY
    public var noseAndMouth: SIMD4<Float>       // x=noseX, y=noseY, z=mouthX, w=mouthY
    public var mouthCorners: SIMD4<Float>       // x=leftCornerX, y=leftCornerY, z=rightCornerX, w=rightCornerY

    public init(from face: DetectedFaceGeometry) {
        let box = face.boundingBox
        let leftEyeC = face.leftEye.points.isEmpty
            ? CGPoint(x: box.minX + box.width * 0.32, y: box.minY + box.height * 0.38)
            : face.leftEye.centroid
        let rightEyeC = face.rightEye.points.isEmpty
            ? CGPoint(x: box.minX + box.width * 0.68, y: box.minY + box.height * 0.38)
            : face.rightEye.centroid
        let eyeW = max(face.leftEye.boundingBox.width, face.rightEye.boundingBox.width, box.width * 0.16)

        let chinPt = face.faceContour.points.max(by: { $0.y < $1.y })
            ?? CGPoint(x: box.midX, y: box.maxY)
        let noseC = face.nose.points.isEmpty
            ? CGPoint(x: box.midX, y: box.minY + box.height * 0.56)
            : face.nose.centroid
        let mouthC = face.outerLips.points.isEmpty
            ? CGPoint(x: box.midX, y: box.minY + box.height * 0.74)
            : face.outerLips.centroid

        let leftCorner = face.outerLips.points.min(by: { $0.x < $1.x })
            ?? CGPoint(x: mouthC.x - box.width * 0.17, y: mouthC.y)
        let rightCorner = face.outerLips.points.max(by: { $0.x < $1.x })
            ?? CGPoint(x: mouthC.x + box.width * 0.17, y: mouthC.y)

        self.faceCenterAndSize = SIMD4<Float>(Float(box.midX), Float(box.midY), Float(box.width), Float(box.height))
        self.leftEyeAndRadius = SIMD4<Float>(Float(leftEyeC.x), Float(leftEyeC.y), Float(eyeW * 0.75), 0)
        self.rightEyeAndChin = SIMD4<Float>(Float(rightEyeC.x), Float(rightEyeC.y), Float(chinPt.x), Float(chinPt.y))
        self.noseAndMouth = SIMD4<Float>(Float(noseC.x), Float(noseC.y), Float(mouthC.x), Float(mouthC.y))
        self.mouthCorners = SIMD4<Float>(Float(leftCorner.x), Float(leftCorner.y), Float(rightCorner.x), Float(rightCorner.y))
    }

    public static let empty = GPUFaceWarpAnchor(
        faceCenterAndSize: SIMD4<Float>(0.5, 0.5, 0, 0),
        leftEyeAndRadius: SIMD4<Float>(0, 0, 0, 0),
        rightEyeAndChin: SIMD4<Float>(0, 0, 0, 0),
        noseAndMouth: SIMD4<Float>(0, 0, 0, 0),
        mouthCorners: SIMD4<Float>(0, 0, 0, 0)
    )

    public init(
        faceCenterAndSize: SIMD4<Float>,
        leftEyeAndRadius: SIMD4<Float>,
        rightEyeAndChin: SIMD4<Float>,
        noseAndMouth: SIMD4<Float>,
        mouthCorners: SIMD4<Float>
    ) {
        self.faceCenterAndSize = faceCenterAndSize
        self.leftEyeAndRadius = leftEyeAndRadius
        self.rightEyeAndChin = rightEyeAndChin
        self.noseAndMouth = noseAndMouth
        self.mouthCorners = mouthCorners
    }
}

public struct GPUAIBeautyUniforms: Sendable {
    public var reshapeParams0: SIMD4<Float>     // x=slimFace, y=eyeEnlarge, z=noseSlim, w=chinSculpt
    public var reshapeParams1: SIMD4<Float>     // x=smileLift, y=studioRelight, z=glassSkinGlow, w=smartDetailClarity
    public var overlayParams: SIMD4<Float>      // x=showMaskOverlay, y=maskOverlayOpacity, z=splitPosition, w=unused
    public var compareMode: Int32               // 0=edited, 1=split, 2=before
    public var faceCount: Int32                 // 0..4
    public var pad0: Int32
    public var pad1: Int32

    public init(
        settings: RetouchSettings,
        compareMode: CompareMode,
        splitPosition: Float,
        faceCount: Int
    ) {
        let masterOn: Float = settings.aiBeauty.enabled ? 1.0 : 0.0
        let reshapeMul: Float = (settings.aiBeauty.enabled && settings.aiBeauty.faceReshapeEnabled) ? 1.0 : 0.0
        let radMul: Float = (settings.aiBeauty.enabled && settings.aiBeauty.radianceEnabled) ? 1.0 : 0.0

        self.reshapeParams0 = SIMD4<Float>(
            settings.aiBeauty.slimFace * reshapeMul,
            settings.aiBeauty.eyeEnlarge * reshapeMul,
            settings.aiBeauty.noseSlim * reshapeMul,
            settings.aiBeauty.chinSculpt * reshapeMul
        )
        self.reshapeParams1 = SIMD4<Float>(
            settings.aiBeauty.smileLift * reshapeMul,
            settings.aiBeauty.studioRelight * radMul * masterOn,
            settings.aiBeauty.glassSkinGlow * radMul * masterOn,
            settings.aiBeauty.smartDetailClarity * radMul * masterOn
        )
        self.overlayParams = SIMD4<Float>(
            settings.skinMask.showMaskOverlay ? 1.0 : 0.0,
            settings.skinMask.overlayOpacity,
            splitPosition,
            0
        )
        self.compareMode = {
            switch compareMode {
            case .edited: return 0
            case .splitVertical: return 1
            case .beforeOnly: return 2
            }
        }()
        self.faceCount = Int32(min(faceCount, 4))
        self.pad0 = 0
        self.pad1 = 0
    }
}
