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
            0.0,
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
        self.manualSpotCount = Int32(min(manualSpotCount, 120))

        self.smoothParams0 = SIMD4<Float>(
            settings.smoothing.overallSmoothness,
            settings.smoothing.fineTexture,
            settings.smoothing.mediumDefects,
            settings.smoothing.largeUnevenness
        )
        self.smoothParams1 = SIMD4<Float>(
            settings.smoothing.preservePores,
            settings.smoothing.deShine,
            settings.smoothing.reduceRedness,
            settings.smoothing.underEyeBrighten
        )
        self.smoothParams2 = SIMD4<Float>(
            settings.smoothing.wrinkleSoften,
            settings.blemish.autoAcneRemoval,
            settings.blemish.spotSensitivity,
            settings.blemish.acneSize
        )
        self.acneRednessFocus = settings.blemish.rednessFocus
        self.evenSkinTone = settings.skinTone.evenSkinTone
        self.warmth = settings.skinTone.warmth
        self.tint = settings.skinTone.tint

        self.toneParams0 = SIMD4<Float>(
            settings.skinTone.brightness,
            settings.skinTone.contrast,
            settings.skinTone.saturation,
            settings.skinTone.rosyGlow
        )
        self.toneParams1 = SIMD4<Float>(settings.skinTone.tanBronze, 0, 0, 0)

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
