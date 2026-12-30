import Foundation
import SwiftUI
import simd
#if canImport(AppKit)
import AppKit
#endif

// MARK: - Serializable Color Helper

public struct RGBColor: Codable, Equatable, Hashable, Sendable {
    public var r: Float
    public var g: Float
    public var b: Float

    public init(r: Float, g: Float, b: Float) {
        self.r = r
        self.g = g
        self.b = b
    }

    public var simd3: SIMD3<Float> {
        SIMD3<Float>(r, g, b)
    }

    public var swiftUIColor: Color {
        Color(red: Double(r), green: Double(g), blue: Double(b))
    }

    public static func fromSwiftUI(_ color: Color) -> RGBColor {
        #if canImport(AppKit)
        let nsColor = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(red: 0.8, green: 0.3, blue: 0.35, alpha: 1.0)
        return RGBColor(
            r: Float(nsColor.redComponent),
            g: Float(nsColor.greenComponent),
            b: Float(nsColor.blueComponent)
        )
        #else
        return RGBColor(r: 0.8, g: 0.3, blue: 0.35)
        #endif
    }

    // Curated studio makeup swatches
    public static let lipNaturalRose = RGBColor(r: 0.76, g: 0.34, b: 0.38)
    public static let lipCoralPeach  = RGBColor(r: 0.86, g: 0.42, b: 0.33)
    public static let lipClassicRed  = RGBColor(r: 0.74, g: 0.12, b: 0.16)
    public static let lipBerryPlum   = RGBColor(r: 0.56, g: 0.18, b: 0.34)
    public static let lipNudePink    = RGBColor(r: 0.78, g: 0.49, b: 0.47)

    public static let blushSoftRose  = RGBColor(r: 0.86, g: 0.44, b: 0.48)
    public static let blushWarmPeach = RGBColor(r: 0.90, g: 0.53, b: 0.38)
    public static let blushTerracotta = RGBColor(r: 0.75, g: 0.39, b: 0.32)

    public static let shadowChampagne = RGBColor(r: 0.72, g: 0.57, b: 0.48)
    public static let shadowSmokyTaupe = RGBColor(r: 0.38, g: 0.31, b: 0.32)
    public static let shadowRoseGold  = RGBColor(r: 0.76, g: 0.48, b: 0.45)
}

// MARK: - Active Editing Tool

public enum EditorTool: String, CaseIterable, Identifiable, Sendable {
    case inspect = "View"
    case spotHeal = "Acne Heal"
    case maskAdd = "Mask +"
    case maskErase = "Mask -"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .inspect: return "hand.raised"
        case .spotHeal: return "bandage"
        case .maskAdd: return "paintbrush.pointed"
        case .maskErase: return "eraser"
        }
    }

    public var tooltip: String {
        switch self {
        case .inspect: return "Pan & Zoom (V)"
        case .spotHeal: return "Manual Acne / Blemish Spot Healing Brush (J)"
        case .maskAdd: return "Paint to Add Skin Mask Area (B)"
        case .maskErase: return "Erase from Skin Mask Area (E)"
        }
    }
}

public enum CompareMode: String, CaseIterable, Identifiable, Sendable {
    case edited = "Edited"
    case splitVertical = "Split"
    case beforeOnly = "Before"

    public var id: String { rawValue }
}

public enum BlushStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case naturalApple = "Natural Apple"
    case sculptedCheek = "Sculpted"
    case sunKissed = "Sun-Kissed"

    public var id: String { rawValue }
}

// MARK: - Manual Spot Healing Point

public struct HealSpot: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    /// Normalized texture coordinate [0, 1] (top-left origin)
    public var centerX: Float
    public var centerY: Float
    /// Normalized radius relative to image min dimension
    public var radius: Float
    /// Optional explicit sample offset; if 0, GPU automatically samples healthy ring around spot
    public var sourceOffsetX: Float
    public var sourceOffsetY: Float
    /// Blend strength 0..1
    public var strength: Float

    public init(
        centerX: Float,
        centerY: Float,
        radius: Float = 0.015,
        sourceOffsetX: Float = 0,
        sourceOffsetY: Float = 0,
        strength: Float = 0.92
    ) {
        self.centerX = centerX
        self.centerY = centerY
        self.radius = radius
        self.sourceOffsetX = sourceOffsetX
        self.sourceOffsetY = sourceOffsetY
        self.strength = strength
    }
}

public enum SkinSelectionScope: String, CaseIterable, Codable, Identifiable, Sendable {
    case faceOnly = "Face Only"
    case faceAndNeck = "Face + Neck"
    case faceAndBody = "Face + Body"

    public var id: String { rawValue }
}

// MARK: - Skin Mask Settings (Auto Select Kulit Wajah)

public struct SkinMaskSettings: Codable, Equatable, Sendable {
    public var autoDetectEnabled: Bool = true
    public var manualMaskEnabled: Bool = true
    public var selectionScope: SkinSelectionScope = .faceAndNeck
    public var excludeHairAndClothing: Bool = true
    public var edgeBarrierStrength: Float = 0.72  // 0..1 how strictly mask stops at collars, hair & cloth edges
    public var sensitivity: Float = 0.58          // 0..1 how strongly adaptive skin color is matched
    public var colorTolerance: Float = 0.45       // 0..1 tolerance in YCbCr space
    public var feather: Float = 0.35              // 0..1 edge softness
    public var excludeEyesAndBrows: Bool = true
    public var excludeLips: Bool = true
    public var showMaskOverlay: Bool = false
    public var overlayOpacity: Float = 0.48

    public init() {}
}

// MARK: - Skin Smoothing & Repair (Perbaiki Kulit - Frequency Separation)

public struct SkinSmoothingSettings: Codable, Equatable, Sendable {
    public var textureSmoothingEnabled: Bool = true
    public var imperfectionRepairEnabled: Bool = true
    public var overallSmoothness: Float = 0.45   // Master smoothing amount (0..1)
    public var fineTexture: Float = 0.35         // Small pores / fine grain (0..1)
    public var mediumDefects: Float = 0.50       // Medium unevenness / blotches (0..1)
    public var largeUnevenness: Float = 0.30     // Broad tonal transitions / shadows (0..1)
    public var preservePores: Float = 0.72       // High-frequency pore restoration (0..1)
    public var deShine: Float = 0.25             // Specular oil/glare suppression (0..1)
    public var reduceRedness: Float = 0.20       // Neutralize erythema / rosacea (0..1)
    public var underEyeBrighten: Float = 0.30    // Dark circle lift (0..1)
    public var wrinkleSoften: Float = 0.20       // Gentle crease softening (0..1)

    public init() {}
}

// MARK: - Blemish & Acne Removal (Hilangkan Jerawat)

public struct BlemishRemovalSettings: Codable, Equatable, Sendable {
    public var autoAcneEnabled: Bool = true
    public var manualSpotsEnabled: Bool = true
    public var autoAcneRemoval: Float = 0.45     // Automatic acne/pimple detection & healing (0..1)
    public var spotSensitivity: Float = 0.55     // Threshold for distinguishing blemishes vs natural texture (0..1)
    public var acneSize: Float = 0.50            // Target blemish diameter scale (0..1)
    public var rednessFocus: Float = 0.60        // Bias detection toward inflamed red blemishes (0..1)
    public var manualSpots: [HealSpot] = []

    public init() {}
}

// MARK: - Makeup Enhancement (Perbaiki Makeup)

public struct MakeupSettings: Codable, Equatable, Sendable {
    // Section Master Toggles (On/Off)
    public var lipsEnabled: Bool = false
    public var blushEnabled: Bool = false
    public var eyesEnabled: Bool = true
    public var sculptEnabled: Bool = true

    // Lips
    public var lipIntensity: Float = 0.0         // 0..1
    public var lipColor: RGBColor = .lipNaturalRose
    public var lipGloss: Float = 0.15            // 0..1 specular lip highlight
    public var lipSmoothing: Float = 0.20        // 0..1 smooth lip lines

    // Blush
    public var blushIntensity: Float = 0.0       // 0..1
    public var blushColor: RGBColor = .blushSoftRose
    public var blushSoftness: Float = 0.65       // 0..1
    public var blushStyle: BlushStyle = .naturalApple

    // Eyes & Brows
    public var eyeBrighten: Float = 0.25         // 0..1 sclera brighten & catchlight
    public var irisClarity: Float = 0.20         // 0..1 sharpen/pop iris
    public var eyeshadowIntensity: Float = 0.0   // 0..1
    public var eyeshadowColor: RGBColor = .shadowChampagne
    public var eyelinerIntensity: Float = 0.0    // 0..1 upper lash line definition
    public var eyebrowEnhance: Float = 0.15      // 0..1 deepen & define brows

    // Teeth & Face Sculpting
    public var teethWhitening: Float = 0.20      // 0..1
    public var contourIntensity: Float = 0.0     // 0..1 cheekbone & jaw shadow sculpt
    public var highlightIntensity: Float = 0.0   // 0..1 nose bridge, cheekbone, forehead glow

    public init() {}
}

// MARK: - Skin Tone & Color Grading

public struct SkinToneSettings: Codable, Equatable, Sendable {
    public var harmonizationEnabled: Bool = true
    public var colorBalanceEnabled: Bool = true
    public var evenSkinTone: Float = 0.35        // Harmonize skin hue variance toward median skin tone (0..1)
    public var warmth: Float = 0.0               // -1..1 (cool to warm)
    public var tint: Float = 0.0                 // -1..1 (green to magenta)
    public var brightness: Float = 0.0           // -1..1
    public var contrast: Float = 0.0             // -1..1
    public var saturation: Float = 0.0           // -1..1
    public var rosyGlow: Float = 0.0             // 0..1 healthy subtle pink radiance
    public var tanBronze: Float = 0.0            // 0..1 golden tan

    public init() {}
}

// MARK: - AI Beauty Settings (Neural Analysis + Landmark Face Sculpt + Studio Relight)

public enum AIBeautyStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case naturalAI = "Natural AI"
    case koreanGlass = "Glass Skin"
    case studioEditorial = "Editorial"
    case bridalGlam = "Bridal Glam"

    public var id: String { rawValue }

    public var summary: String {
        switch self {
        case .naturalAI: return "Retouch cerdas seimbang sesuai kondisi kulit foto asli"
        case .koreanGlass: return "Kulit bening glowing dewy, mata cerah & V-line lembut"
        case .studioEditorial: return "Standar majalah: bebas minyak, tekstur rata & kontur tegas"
        case .bridalGlam: return "Cerah hangat romantis dengan makeup harmonis & gigi putih"
        }
    }
}

public struct AIBeautySettings: Codable, Equatable, Sendable {
    public var enabled: Bool = true
    public var faceReshapeEnabled: Bool = false
    public var radianceEnabled: Bool = false

    public var style: AIBeautyStyle = .naturalAI
    public var masterStrength: Float = 0.70      // 0..1 scales AI Auto Beauty recommendations

    // Landmark-guided AI Face Sculpt & Reshape (Metal RBF warp)
    public var slimFace: Float = 0.0             // 0..1 slim cheeks & jawline
    public var eyeEnlarge: Float = 0.0           // 0..1 natural eye enlargement
    public var noseSlim: Float = 0.0             // 0..1 slim nose wings
    public var chinSculpt: Float = 0.0           // 0..1 subtle V-chin taper
    public var smileLift: Float = 0.0            // 0..1 subtle lip-corner lift

    // AI Studio Relighting & Glass Skin Radiance
    public var studioRelight: Float = 0.0        // 0..1 balanced 3D facial fill light
    public var glassSkinGlow: Float = 0.0        // 0..1 subtle translucent specular radiance
    public var smartDetailClarity: Float = 0.0   // 0..1 micro-clarity on eyes/brows/hair

    public init() {}
}

// MARK: - Master Retouch Settings

public struct RetouchSettings: Codable, Equatable, Sendable {
    public var skinMask = SkinMaskSettings()
    public var smoothing = SkinSmoothingSettings()
    public var blemish = BlemishRemovalSettings()
    public var makeup = MakeupSettings()
    public var skinTone = SkinToneSettings()
    public var aiBeauty = AIBeautySettings()

    public init() {}

    public static let clean = RetouchSettings.makeClean()

    private static func makeClean() -> RetouchSettings {
        var s = RetouchSettings()
        s.smoothing.textureSmoothingEnabled = false
        s.smoothing.imperfectionRepairEnabled = false
        s.smoothing.overallSmoothness = 0
        s.smoothing.fineTexture = 0
        s.smoothing.mediumDefects = 0
        s.smoothing.largeUnevenness = 0
        s.smoothing.deShine = 0
        s.smoothing.reduceRedness = 0
        s.smoothing.underEyeBrighten = 0
        s.smoothing.wrinkleSoften = 0
        s.blemish.autoAcneEnabled = false
        s.blemish.autoAcneRemoval = 0
        s.makeup.lipsEnabled = false
        s.makeup.blushEnabled = false
        s.makeup.eyesEnabled = false
        s.makeup.sculptEnabled = false
        s.makeup.eyeBrighten = 0
        s.makeup.irisClarity = 0
        s.makeup.eyebrowEnhance = 0
        s.makeup.teethWhitening = 0
        s.makeup.lipGloss = 0
        s.makeup.lipSmoothing = 0
        s.skinTone.harmonizationEnabled = false
        s.skinTone.colorBalanceEnabled = false
        s.skinTone.evenSkinTone = 0
        s.aiBeauty.enabled = false
        s.aiBeauty.faceReshapeEnabled = false
        s.aiBeauty.radianceEnabled = false
        return s
    }
}

// MARK: - Retouch Presets (SkinFiner-style)

public struct RetouchPreset: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var name: String
    public var subtitle: String
    public var category: String
    public var isBuiltIn: Bool
    public var settings: RetouchSettings

    public init(
        id: UUID = UUID(),
        name: String,
        subtitle: String,
        category: String = "Portrait",
        isBuiltIn: Bool = false,
        settings: RetouchSettings
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.category = category
        self.isBuiltIn = isBuiltIn
        self.settings = settings
    }

    public static let builtInPresets: [RetouchPreset] = {
        // 1. Natural Retouch
        var natural = RetouchSettings()
        natural.smoothing.overallSmoothness = 0.42
        natural.smoothing.fineTexture = 0.30
        natural.smoothing.mediumDefects = 0.45
        natural.smoothing.preservePores = 0.80
        natural.smoothing.deShine = 0.25
        natural.smoothing.reduceRedness = 0.22
        natural.smoothing.underEyeBrighten = 0.28
        natural.blemish.autoAcneRemoval = 0.48
        natural.makeup.eyesEnabled = true
        natural.makeup.sculptEnabled = true
        natural.makeup.eyeBrighten = 0.25
        natural.makeup.irisClarity = 0.18
        natural.makeup.teethWhitening = 0.20
        natural.skinTone.evenSkinTone = 0.35

        // 2. Acne & Blemish Clear
        var acneClear = RetouchSettings()
        acneClear.smoothing.overallSmoothness = 0.48
        acneClear.smoothing.mediumDefects = 0.62
        acneClear.smoothing.preservePores = 0.78
        acneClear.smoothing.reduceRedness = 0.55
        acneClear.smoothing.deShine = 0.38
        acneClear.blemish.autoAcneRemoval = 0.82
        acneClear.blemish.spotSensitivity = 0.72
        acneClear.blemish.rednessFocus = 0.78
        acneClear.skinTone.evenSkinTone = 0.52

        // 3. Studio Glamour
        var glamour = RetouchSettings()
        glamour.smoothing.overallSmoothness = 0.68
        glamour.smoothing.fineTexture = 0.55
        glamour.smoothing.mediumDefects = 0.70
        glamour.smoothing.largeUnevenness = 0.45
        glamour.smoothing.preservePores = 0.62
        glamour.smoothing.deShine = 0.45
        glamour.smoothing.underEyeBrighten = 0.48
        glamour.blemish.autoAcneRemoval = 0.68
        glamour.makeup.lipsEnabled = true
        glamour.makeup.blushEnabled = true
        glamour.makeup.eyesEnabled = true
        glamour.makeup.sculptEnabled = true
        glamour.makeup.lipIntensity = 0.42
        glamour.makeup.lipColor = .lipNaturalRose
        glamour.makeup.lipGloss = 0.35
        glamour.makeup.blushIntensity = 0.32
        glamour.makeup.blushColor = .blushSoftRose
        glamour.makeup.eyeBrighten = 0.40
        glamour.makeup.irisClarity = 0.35
        glamour.makeup.eyeshadowIntensity = 0.26
        glamour.makeup.eyelinerIntensity = 0.30
        glamour.makeup.eyebrowEnhance = 0.28
        glamour.makeup.contourIntensity = 0.25
        glamour.makeup.highlightIntensity = 0.30
        glamour.skinTone.evenSkinTone = 0.55
        glamour.skinTone.rosyGlow = 0.18

        // 4. Bridal / Soft Makeup
        var bridal = RetouchSettings()
        bridal.smoothing.overallSmoothness = 0.58
        bridal.smoothing.preservePores = 0.70
        bridal.smoothing.deShine = 0.40
        bridal.smoothing.underEyeBrighten = 0.42
        bridal.blemish.autoAcneRemoval = 0.60
        bridal.makeup.lipsEnabled = true
        bridal.makeup.blushEnabled = true
        bridal.makeup.eyesEnabled = true
        bridal.makeup.sculptEnabled = true
        bridal.makeup.lipIntensity = 0.36
        bridal.makeup.lipColor = .lipNudePink
        bridal.makeup.lipGloss = 0.30
        bridal.makeup.blushIntensity = 0.28
        bridal.makeup.blushColor = .blushWarmPeach
        bridal.makeup.eyeshadowIntensity = 0.22
        bridal.makeup.eyeshadowColor = .shadowRoseGold
        bridal.makeup.eyelinerIntensity = 0.22
        bridal.makeup.eyeBrighten = 0.35
        bridal.makeup.teethWhitening = 0.35
        bridal.makeup.highlightIntensity = 0.25
        bridal.skinTone.evenSkinTone = 0.45
        bridal.skinTone.warmth = 0.08
        bridal.skinTone.brightness = 0.06

        // 5. Porcelain Matte
        var porcelain = RetouchSettings()
        porcelain.smoothing.overallSmoothness = 0.64
        porcelain.smoothing.fineTexture = 0.50
        porcelain.smoothing.mediumDefects = 0.60
        porcelain.smoothing.preservePores = 0.65
        porcelain.smoothing.deShine = 0.68
        porcelain.smoothing.reduceRedness = 0.40
        porcelain.blemish.autoAcneRemoval = 0.58
        porcelain.skinTone.evenSkinTone = 0.58
        porcelain.skinTone.brightness = 0.12
        porcelain.skinTone.warmth = -0.08
        porcelain.skinTone.saturation = -0.08

        // 6. Golden Sun-Kissed
        var golden = RetouchSettings()
        golden.smoothing.overallSmoothness = 0.46
        golden.smoothing.preservePores = 0.76
        golden.smoothing.deShine = 0.22
        golden.blemish.autoAcneRemoval = 0.45
        golden.makeup.lipsEnabled = true
        golden.makeup.blushEnabled = true
        golden.makeup.sculptEnabled = true
        golden.makeup.blushIntensity = 0.24
        golden.makeup.blushStyle = .sunKissed
        golden.makeup.blushColor = .blushTerracotta
        golden.makeup.lipIntensity = 0.28
        golden.makeup.lipColor = .lipCoralPeach
        golden.makeup.highlightIntensity = 0.28
        golden.skinTone.evenSkinTone = 0.40
        golden.skinTone.warmth = 0.20
        golden.skinTone.tanBronze = 0.28

        // 7. Men's Crisp Natural
        var mens = RetouchSettings()
        mens.smoothing.overallSmoothness = 0.26
        mens.smoothing.fineTexture = 0.15
        mens.smoothing.mediumDefects = 0.35
        mens.smoothing.preservePores = 0.92
        mens.smoothing.deShine = 0.45
        mens.smoothing.reduceRedness = 0.28
        mens.smoothing.underEyeBrighten = 0.25
        mens.blemish.autoAcneRemoval = 0.55
        mens.makeup.eyeBrighten = 0.18
        mens.makeup.eyebrowEnhance = 0.12
        mens.makeup.teethWhitening = 0.18
        mens.skinTone.evenSkinTone = 0.25
        mens.skinTone.contrast = 0.08

        return [
            RetouchPreset(name: "Natural Retouch", subtitle: "Balanced smoothing with natural pores", category: "Everyday", isBuiltIn: true, settings: natural),
            RetouchPreset(name: "Acne Clear", subtitle: "Targeted blemish & redness removal", category: "Repair", isBuiltIn: true, settings: acneClear),
            RetouchPreset(name: "Studio Glamour", subtitle: "Full skin polish & editorial makeup", category: "Beauty", isBuiltIn: true, settings: glamour),
            RetouchPreset(name: "Bridal Soft", subtitle: "Radiant skin & romantic peach-rose makeup", category: "Beauty", isBuiltIn: true, settings: bridal),
            RetouchPreset(name: "Porcelain Matte", subtitle: "Oil-free bright luminous finish", category: "Editorial", isBuiltIn: true, settings: porcelain),
            RetouchPreset(name: "Golden Glow", subtitle: "Warm bronze sun-kissed tone", category: "Editorial", isBuiltIn: true, settings: golden),
            RetouchPreset(name: "Men's Crisp", subtitle: "High pore retention, anti-shine & blemish clear", category: "Everyday", isBuiltIn: true, settings: mens)
        ]
    }()
}
