import Foundation
import CoreGraphics
import simd

/// Normalized landmark polygon in top-left image coordinate space (0...1, 0...1).
public struct NormalizedPolygon: Equatable, Sendable {
    public var points: [CGPoint]

    public init(points: [CGPoint]) {
        self.points = points
    }

    public var centroid: CGPoint {
        guard !points.isEmpty else { return .zero }
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }

    public var boundingBox: CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// Complete geometric representation of a single detected face in top-left normalized coordinates.
public struct DetectedFaceGeometry: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public var boundingBox: CGRect
    public var faceContour: NormalizedPolygon
    public var leftEye: NormalizedPolygon
    public var rightEye: NormalizedPolygon
    public var leftEyebrow: NormalizedPolygon
    public var rightEyebrow: NormalizedPolygon
    public var outerLips: NormalizedPolygon
    public var innerLips: NormalizedPolygon
    public var noseCrest: NormalizedPolygon
    public var nose: NormalizedPolygon
    public var leftPupil: CGPoint?
    public var rightPupil: CGPoint?
    public var rollAngle: Double
    public var yawAngle: Double

    /// Estimated forehead polygon projected smoothly above the eyebrows using face proportions.
    public var estimatedForehead: NormalizedPolygon {
        let browPoints = leftEyebrow.points + rightEyebrow.points
        guard !browPoints.isEmpty else {
            return NormalizedPolygon(points: [])
        }
        let minX = browPoints.map(\.x).min() ?? boundingBox.minX
        let maxX = browPoints.map(\.x).max() ?? boundingBox.maxX
        let browTopY = browPoints.map(\.y).min() ?? (boundingBox.minY + boundingBox.height * 0.3)
        let foreheadTopY = max(0.0, boundingBox.minY - boundingBox.height * 0.14)
        let midX = (minX + maxX) * 0.5
        let halfW = (maxX - minX) * 0.56

        return NormalizedPolygon(points: [
            CGPoint(x: max(0, midX - halfW), y: browTopY),
            CGPoint(x: max(0, midX - halfW * 0.88), y: foreheadTopY + (browTopY - foreheadTopY) * 0.25),
            CGPoint(x: midX, y: foreheadTopY),
            CGPoint(x: min(1, midX + halfW * 0.88), y: foreheadTopY + (browTopY - foreheadTopY) * 0.25),
            CGPoint(x: min(1, midX + halfW), y: browTopY)
        ])
    }

    /// Full facial oval polygon combining jaw contour + estimated forehead.
    public var fullFaceOval: NormalizedPolygon {
        var pts = faceContour.points
        let forehead = estimatedForehead.points.reversed()
        pts.append(contentsOf: forehead)
        return NormalizedPolygon(points: pts)
    }
}

/// Adaptive skin chromaticity statistics sampled directly from the detected face's cheeks & forehead,
/// plus sampled clothing/torso and hair chromaticities for active non-skin rejection.
public struct AdaptiveSkinProfile: Equatable, Sendable {
    /// Mean skin color in normalized YCbCr [0..1]
    public var meanYCbCr: SIMD3<Float>
    /// Standard deviation in YCbCr [0..1]
    public var stdYCbCr: SIMD3<Float>
    /// Mean skin color in sRGB [0..1] for Even Skin Tone target harmonization
    public var meanRGB: SIMD3<Float>
    /// Sampled clothing/torso color in YCbCr [0..1] for active anti-clothing rejection
    public var clothingYCbCr: SIMD3<Float>
    public var hasClothingSample: Bool
    /// Sampled hair/headscarf color above forehead in YCbCr [0..1] for active anti-hair rejection
    public var hairYCbCr: SIMD3<Float>
    public var hasHairSample: Bool

    public init(
        meanYCbCr: SIMD3<Float>,
        stdYCbCr: SIMD3<Float>,
        meanRGB: SIMD3<Float>,
        clothingYCbCr: SIMD3<Float> = SIMD3<Float>(0, 0.5, 0.5),
        hasClothingSample: Bool = false,
        hairYCbCr: SIMD3<Float> = SIMD3<Float>(0.1, 0.5, 0.5),
        hasHairSample: Bool = false
    ) {
        self.meanYCbCr = meanYCbCr
        self.stdYCbCr = stdYCbCr
        self.meanRGB = meanRGB
        self.clothingYCbCr = clothingYCbCr
        self.hasClothingSample = hasClothingSample
        self.hairYCbCr = hairYCbCr
        self.hasHairSample = hasHairSample
    }

    public static let universalFallback = AdaptiveSkinProfile(
        meanYCbCr: SIMD3<Float>(0.58, 0.41, 0.61),
        stdYCbCr: SIMD3<Float>(0.22, 0.068, 0.075),
        meanRGB: SIMD3<Float>(0.74, 0.56, 0.47)
    )
}

/// Output of Apple Vision Neural Engine face, body pose & person analysis.
public struct FaceAnalysisResult: @unchecked Sendable {
    public var faces: [DetectedFaceGeometry]
    public var skinProfile: AdaptiveSkinProfile
    /// RGBA8 image: R = strict face skin oval, G = outer lips (minus inner mouth), B = eyes+brows exclusion, A = inner teeth/mouth
    public var anatomyMaskImage: CGImage?
    /// RGBA8 image: R = cheek blush zone, G = eyeshadow+eyeliner zone, B = under-eye zone, A = contour(<0.5)/highlight(>0.5)
    public var makeupZoneMaskImage: CGImage?
    /// RGBA8 semantic human skin mask (non-premultiplied):
    /// R = strict face-only skin probability (hair/bg rejected),
    /// G = geodesic collar-stopped face + neck skin mask (blocks clothing),
    /// B = pose-guided exposed body skin mask (neck/shoulders/arms minus clothing),
    /// A = raw Vision person silhouette
    public var semanticSkinMaskImage: CGImage?
    /// Additional eye mask specifically separating iris/sclera (R=eye interior, G=eyebrows, B=eyeliner strip, A=unused)
    public var eyeDetailMaskImage: CGImage?
    public var hasBodyPose: Bool
    public var analysisTimeMs: Double

    public var hasFaces: Bool { !faces.isEmpty }
}
