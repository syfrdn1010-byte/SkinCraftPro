# SkinCraft Pro — Native macOS Apple Silicon Portrait & Skin Retouching Studio

**SkinCraft Pro** adalah aplikasi native macOS yang dioptimalkan khusus untuk **Apple Silicon (M1 / M2 / M3 / M4)** dengan fitur retouch wajah profesional setara **SkinFiner**: deteksi otomatis kulit wajah (*Auto Skin Mask*), penghilang jerawat otomatis & manual (*Acne & Blemish Removal*), perbaikan kulit berbasis *Frequency Separation* yang mempertahankan pori-pori alami, perbaikan makeup presisi berbasis landmark wajah, *Skin Tone Grading*, preset studio, dan *Batch Retouching*.

---

## Fitur Utama

### 1. Auto Select Kulit Wajah (Apple Vision Neural Engine + Metal GPU)
- **Deteksi 76-Point Face Landmarks & Person Segmentation** berjalan langsung di **Apple Neural Engine** (`VNDetectFaceLandmarksRequest` + `VNGeneratePersonSegmentationRequest`).
- **Adaptive YCbCr Skin Color Profiling**: secara otomatis mengambil sampel warna kulit asli dari pipi & dahi subjek sehingga akurat untuk segala jenis warna kulit (*Fitzpatrick I–VI*) dan berbagai pencahayaan studio.
- **Proteksi Otomatis**: mata, alis, bulu mata, bibir, dan gigi otomatis dikecualikan agar tetap tajam.
- **Show Mask Overlay (Rubylith)** mirip SkinFiner + **Manual Mask Brush (`+` / `-`)** dengan pengaturan *Size*, *Hardness*, dan *Opacity* secara real-time di GPU.

### 2. Perbaiki Kulit (*Frequency Separation* 16-bit Float di Metal GPU)
- **Auto-Texture Smoothing** multi-skala (*Overall Smoothness*, *Fine Texture*, *Medium Defects*, *Large Unevenness*).
- **Preserve Natural Pores**: mengembalikan detail pori mikro secara selektif agar kulit halus alami dan tidak terlihat seperti plastik.
- **De-Shine (Anti-Minyak)**: meredam kilap berlebih di dahi, hidung, dan pipi.
- **Reduce Redness**: menetralkan kemerahan/iritasi kulit.
- **Under-Eye Dark Circles**: mencerahkan kantung mata dan menetralkan bayangan gelap secara presisi di bawah kelopak mata.
- **Soften Wrinkles**: menghaluskan garis halus tanpa merusak kontur wajah.

### 3. Hilangkan Jerawat (Otomatis & Manual)
- **Auto Acne & Blemish Detection**: secara otomatis mendeteksi jerawat meradang (kemerahan lokal), bekas jerawat gelap, dan komedo di dalam area kulit, lalu merekonstruksi piksel dengan tekstur kulit sehat di sekitarnya.
- **Manual Spot Healing Brush (`J`)**: klik langsung pada jerawat, noda, atau tahi lalat membandel di canvas untuk perbaikan harmonik yang menyatu dengan tekstur & pencahayaan sekitar.

### 4. Perbaiki Makeup (Berbasis Landmark Wajah Presisi)
- **Lips (Bibir)**: pewarna bibir realistis (*Natural Rose, Coral Peach, Classic Red, Berry Plum, Nude Pink* + Color Picker custom), *Lip Gloss / Shine*, dan *Lip Line Smoothing*.
- **Cheek Blush (Perona Pipi)**: 3 gaya penempatan otomatis (*Natural Apple*, *Sculpted*, *Sun-Kissed*) yang mengikuti kontur tulang pipi.
- **Eyes & Eyebrows**: *Eye Brightening* (memutihkan sclera), *Iris Clarity* (mempertajam kilau mata), *Eyeshadow* pada kelopak atas, *Eyeliner* garis bulu mata atas, dan *Eyebrow Definition*.
- **Teeth Whitening**: pemutihan gigi alami hanya pada enamel gigi di area mulut terbuka.
- **Contour & Highlight**: sculpting tulang pipi, rahang, batang hidung, dahi, dan dagu.

### 5. Skin Tone, Preset & Batch Processing
- **Even Skin Tone**: meratakan belang warna kulit sambil mempertahankan pencahayaan 3D.
- **Warmth, Tint, Brightness, Contrast, Saturation, Rosy Glow, Golden Tan/Bronze**.
- **7 Built-in Studio Presets** (*Natural Retouch, Acne Clear, Studio Glamour, Bridal Soft, Porcelain Matte, Golden Glow, Men's Crisp*) + simpan **Custom Presets**.
- **Before / Split / Original Compare View** dengan garis pemisah yang dapat digeser.
- **Export Full Resolution** (JPEG, PNG, TIFF Lossless, HEIC) dan **Batch Retouch Folder** untuk memproses banyak foto portrait sekaligus.

---

## Arsitektur Apple Silicon

```text
Sources/SkinCraftPro/
├── SkinCraftProApp.swift              # Entry point SwiftUI macOS + keyboard shortcuts
├── Models/
│   ├── RetouchSettings.swift          # Parameter retouch, makeup, acne, presets
│   └── FaceAnalysisResult.swift       # Geometri 76-point landmark & adaptive skin profile
├── Engine/
│   ├── FaceDetectionEngine.swift      # Apple Vision Neural Engine + multi-channel mask rasterizer
│   ├── ShaderUniforms.swift           # Struct uniform SIMD byte-aligned (Swift <-> Metal)
│   ├── MetalRetouchRenderer.swift     # Pipeline Metal 16-bit Unified Memory (60fps + Full-Res Export)
│   └── ImageIOAndBatchService.swift   # EXIF-aware loader (RAW/HEIC/JPEG/PNG/TIFF) & Batch Processor
├── Shaders/
│   └── SkinRetouchShaders.metal       # 5 GPU Compute Kernels (Mask, Brush, Acne Heal, Bilateral, Makeup)
├── ViewModels/
│   └── RetouchEditorViewModel.swift   # State management, Undo/Redo, 60Hz coalesced rendering
└── Views/
    ├── ContentView.swift              # Workspace Dark Pro Studio 3-kolom + GPU telemetry
    ├── RetouchCanvasView.swift        # Canvas interaktif, Drag & Drop, Split View, Live Brush Cursor
    ├── InspectorPanelsView.swift      # Panel Skin Mask, Smooth, Acne, Makeup, Tone, Presets
    └── ExportAndBatchSheets.swift     # Dialog Export & Batch Retouching
```

---

## Cara Build & Menjalankan di Mac Apple Silicon (M1 / M2 / M3 / M4)

### Prasyarat
- Mac dengan chip **Apple Silicon (`arm64`)** — M1, M2, M3, atau M4
- **macOS 14.0 (Sonoma)** atau lebih baru
- **Xcode 15.4+** atau Xcode Command Line Tools (`xcode-select --install`)

### Opsi 1 — Build Langsung Menjadi `SkinCraftPro.app` (Tercepat)
```bash
cd SkinCraftPro
chmod +x scripts/build_app.sh
./scripts/build_app.sh
open dist/SkinCraftPro.app
```

### Opsi 2 — Jalankan via Swift Package Manager
```bash
cd SkinCraftPro
swift run -c release
```

### Opsi 3 — Buka di Xcode
- Cara langsung: buka `Package.swift` di Xcode (`open Package.swift`), pilih skema `SkinCraftPro` > **My Mac (Apple Silicon)**, lalu tekan **⌘R**.
- Atau generate `.xcodeproj` menggunakan XcodeGen:
  ```bash
  brew install xcodegen
  xcodegen generate
  open SkinCraftPro.xcodeproj
  ```

---

## Pintasan Keyboard (Shortcuts)

| Shortcut | Fungsi |
| :--- | :--- |
| `⌘O` | Buka foto portrait (RAW, JPEG, PNG, HEIC, TIFF) |
| `⌘E` | Export resolusi penuh |
| `⇧⌘B` | Batch Retouch banyak foto |
| `⌘Z` / `⇧⌘Z` | Undo / Redo |
| `⇧⌘D` | Jalankan ulang Auto Detect Face & Skin |
| `V` | Tool View / Pan |
| `J` | Manual Acne / Spot Healing Brush |
| `B` | Manual Skin Mask Add Brush (`+`) |
| `E` | Manual Skin Mask Erase Brush (`-`) |
| `[` / `]` | Perkecil / Perbesar ukuran brush |
| `M` | Toggle Skin Mask Overlay (Merah) |
| `\` | Toggle Split Before / After |
