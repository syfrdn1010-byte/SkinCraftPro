#include <metal_stdlib>
using namespace metal;

// MARK: - Shared Uniform Structs (1:1 layout match with ShaderUniforms.swift)

struct GPUSkinRetouchUniforms {
    float4 meanYCbCr;                   // xyz = adaptive mean YCbCr, w = hasFace
    float4 stdYCbCr;                    // xyz = adaptive std YCbCr
    float4 meanSkinRGB;                 // xyz = mean skin RGB
    float4 clothingYCbCr;               // xyz = sampled clothing YCbCr, w = hasClothingSample
    float4 hairYCbCr;                   // xyz = sampled hair YCbCr, w = hasHairSample

    float4 maskParams0;                 // x=autoEnabled, y=sensitivity, z=colorTolerance, w=feather
    float4 maskParams1;                 // x=selectionScope(0/1/2), y=excludeEyes, z=excludeLips, w=showOverlay
    float4 maskParams2;                 // x=excludeHairAndClothing, y=edgeBarrierStrength
    float  maskOverlayOpacity;
    int    compareMode;                 // 0=edited, 1=split, 2=before
    float  splitPosition;
    int    manualSpotCount;

    float4 smoothParams0;               // x=overall, y=fine, z=medium, w=large
    float4 smoothParams1;               // x=preservePores, y=deShine, z=reduceRedness, w=underEyeBrighten
    float4 smoothParams2;               // x=wrinkleSoften, y=autoAcne, z=spotSensitivity, w=acneSize
    float  acneRednessFocus;
    float  evenSkinTone;
    float  warmth;
    float  tint;

    float4 toneParams0;                 // x=brightness, y=contrast, z=saturation, w=rosyGlow
    float4 toneParams1;                 // x=tanBronze

    float4 lipColorAndIntensity;        // rgb = lipColor, w = intensity
    float4 lipFinish;                   // x=gloss, y=smoothing, z=teethWhitening
    float4 blushColorAndIntensity;      // rgb = blushColor, w = intensity
    float4 eyeshadowColorAndIntensity;  // rgb = eyeshadowColor, w = intensity
    float4 eyeMakeupParams;             // x=eyeBrighten, y=irisClarity, z=eyeliner, w=eyebrowEnhance
    float4 sculptParams;                // x=contour, y=highlight, z=blushSoftness
};

struct GPUHealSpot {
    float4 centerAndRadius;             // x=cx, y=cy, z=radius, w=strength
    float4 sourceOffset;                // x=ox, y=oy
};

struct GPUBilateralParams {
    int   radius;
    float spatialSigma;
    float rangeSigma;
    int   horizontal;
};

struct GPUBrushStrokeParams {
    float2 center;
    float2 prevCenter;
    float  radius;
    float  hardness;
    float  opacity;
    int    mode;                        // 1=add, -1=erase, 0=neutral
};

// MARK: - Color Space & Blend Helpers

inline float3 rgbToYCbCr(float3 c) {
    float y  =  0.299000f * c.r + 0.587000f * c.g + 0.114000f * c.b;
    float cb =  0.5f - 0.168736f * c.r - 0.331264f * c.g + 0.500000f * c.b;
    float cr =  0.5f + 0.500000f * c.r - 0.418688f * c.g - 0.081312f * c.b;
    return float3(y, cb, cr);
}

inline float weightedChromaDist(float3 a, float3 b) {
    float3 d = a - b;
    return sqrt(d.x * d.x * 0.25f + d.y * d.y * 2.2f + d.z * d.z * 2.4f);
}

inline float luma709(float3 c) {
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}

inline float3 softLightBlend(float3 base, float3 blend) {
    float3 low  = 2.0f * base * blend + base * base * (1.0f - 2.0f * blend);
    float3 high = sqrt(max(base, float3(0.0001f))) * (2.0f * blend - 1.0f) + 2.0f * base * (1.0f - blend);
    return select(low, high, blend > 0.5f);
}

inline float3 adjustSaturation(float3 c, float sat) {
    float l = luma709(c);
    return mix(float3(l), c, sat);
}

inline float2 clampUV(float2 uv) {
    return clamp(uv, float2(0.0005f), float2(0.9995f));
}

// MARK: - Pass 0: Interactive Manual Skin Mask Brush Painting

kernel void paintManualMask(
    texture2d<float, access::read_write> manualMask [[texture(0)]],
    constant GPUBrushStrokeParams& brush            [[buffer(0)]],
    uint2 gid                                       [[thread_position_in_grid]]
) {
    uint w = manualMask.get_width();
    uint h = manualMask.get_height();
    if (gid.x >= w || gid.y >= h) return;

    float2 size = float2(w, h);
    float2 uv = (float2(gid) + 0.5f) / size;

    // Aspect-corrected distance to stroke line segment [prevCenter, center]
    float minDim = min(size.x, size.y);
    float2 aspect = size / minDim;

    float2 p = uv * aspect;
    float2 a = brush.prevCenter * aspect;
    float2 b = brush.center * aspect;
    float2 ab = b - a;
    float abLenSq = dot(ab, ab);
    float t = (abLenSq > 1e-7f) ? clamp(dot(p - a, ab) / abLenSq, 0.0f, 1.0f) : 0.0f;
    float2 closest = a + t * ab;
    float dist = length(p - closest);

    if (dist > brush.radius) return;

    float innerR = brush.radius * clamp(brush.hardness, 0.0f, 0.95f);
    float falloff = 1.0f - smoothstep(innerR, brush.radius, dist);
    float alpha = falloff * brush.opacity;

    float current = manualMask.read(gid).r;
    float target = (brush.mode > 0) ? 1.0f : ((brush.mode < 0) ? 0.0f : 0.5f);
    float updated = mix(current, target, alpha);
    manualMask.write(float4(updated, updated, updated, 1.0f), gid);
}

// MARK: - Pass 1: Human-Only Auto Select Kulit (Anti-Clothing, Anti-Hair & Collar-Stopped)

kernel void computeSkinMask(
    texture2d<float, access::sample> sourceTex       [[texture(0)]],
    texture2d<float, access::sample> anatomyMaskTex  [[texture(1)]],
    texture2d<float, access::sample> semanticSkinTex [[texture(2)]],
    texture2d<float, access::sample> manualMaskTex   [[texture(3)]],
    texture2d<float, access::write>  skinMaskOut     [[texture(4)]],
    constant GPUSkinRetouchUniforms& u               [[buffer(0)]],
    uint2 gid                                        [[thread_position_in_grid]]
) {
    uint w = skinMaskOut.get_width();
    uint h = skinMaskOut.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(w, h);

    float3 rgb = sourceTex.sample(linSampler, uv).rgb;
    float4 anatomy  = anatomyMaskTex.sample(linSampler, uv);  // R=faceOval, G=lips, B=eyes+brows, A=teeth
    float4 semantic = semanticSkinTex.sample(linSampler, uv); // R=strictFace, G=face+neck(collar-stop), B=face+body, A=person
    float  manual   = manualMaskTex.sample(linSampler, uv).r; // 0.5=neutral, >0.5 add, <0.5 erase

    float mask = 0.0f;

    if (u.maskParams0.x > 0.5f) {
        float3 ycbcr = rgbToYCbCr(rgb);

        // Adaptive Mahalanobis-like distance to sampled subject cheek/forehead skin color
        float tol = mix(0.60f, 1.65f, u.maskParams0.z);
        float3 stdV = max(u.stdYCbCr.xyz * tol, float3(0.055f, 0.020f, 0.022f));
        float3 diff = (ycbcr - u.meanYCbCr.xyz) / stdV;
        float distAdaptive = sqrt(diff.x * diff.x * 0.30f + diff.y * diff.y * 1.25f + diff.z * diff.z * 1.35f);

        float featherWidth = mix(0.24f, 0.95f, u.maskParams0.w);
        float sensitivityThresh = mix(0.95f, 2.15f, u.maskParams0.y);
        float colorProb = 1.0f - smoothstep(sensitivityThresh - featherWidth * 0.45f,
                                            sensitivityThresh + featherWidth * 0.75f,
                                            distAdaptive);

        // Strict human skin chroma guardrail
        float universalCb = smoothstep(0.26f, 0.33f, ycbcr.y) * (1.0f - smoothstep(0.51f, 0.57f, ycbcr.y));
        float universalCr = smoothstep(0.495f, 0.535f, ycbcr.z) * (1.0f - smoothstep(0.71f, 0.78f, ycbcr.z));
        float universalY  = smoothstep(0.07f, 0.14f, ycbcr.x);
        float universalSkin = universalCb * universalCr * universalY;

        float skinColorScore = colorProb * mix(0.40f, 1.0f, universalSkin);

        // Active Anti-Clothing & Anti-Hair rejection (rejects skin-like shirts, hijabs, and hair!)
        float antiClothGuard = 1.0f;
        bool guardEnabled = u.maskParams2.x > 0.5f;
        float barrier = u.maskParams2.y;

        if (guardEnabled) {
            float dSkin = weightedChromaDist(ycbcr, u.meanYCbCr.xyz);

            if (u.clothingYCbCr.w > 0.5f) {
                float dCloth = weightedChromaDist(ycbcr, u.clothingYCbCr.xyz);
                // If pixel is closer to sampled torso clothing color than to cheek skin, suppress it
                float ratioCloth = dCloth / max(dSkin, 0.001f);
                float clothGate = smoothstep(mix(0.62f, 0.96f, barrier), mix(0.95f, 1.28f, barrier), ratioCloth);
                // Keep core inner face protected from accidental rejection if shirt is near-identical to skin
                float faceCoreProtection = smoothstep(0.55f, 0.92f, anatomy.r * semantic.r);
                antiClothGuard *= mix(clothGate, 1.0f, faceCoreProtection * 0.85f);
            }

            if (u.hairYCbCr.w > 0.5f) {
                float dHair = weightedChromaDist(ycbcr, u.hairYCbCr.xyz);
                float ratioHair = dHair / max(dSkin, 0.001f);
                float hairGate = smoothstep(mix(0.58f, 0.88f, barrier), mix(0.92f, 1.22f, barrier), ratioHair);
                antiClothGuard *= hairGate;
            }
        }

        bool hasFace = u.meanYCbCr.w > 0.5f;
        float personMask = semantic.a;

        if (hasFace) {
            // Select anatomical human-skin scope:
            // 0 = Face Only (semantic.r), 1 = Face + Neck collar-stopped (semantic.g), 2 = Face + Body pose-guided (semantic.b)
            float scope = u.maskParams1.x;
            float humanRegion = (scope < 0.5f) ? semantic.r : ((scope < 1.5f) ? semantic.g : semantic.b);

            // Sharpen geodesic collar/edge barrier according to user's Edge Barrier slider
            float barrierLow = mix(0.06f, 0.34f, barrier);
            float barrierHigh = min(0.96f, barrierLow + mix(0.45f, 0.24f, barrier));
            float tightenedRegion = smoothstep(barrierLow, barrierHigh, humanRegion);

            // Inside core face: allow slightly broader color match (preserves acne/redness & facial shadows inside face oval)
            float faceWeight = smoothstep(0.15f, 0.75f, semantic.r);
            float faceColorPass = mix(0.32f, 1.0f, smoothstep(0.08f, 0.52f, skinColorScore));
            // Outside face (neck / exposed arms): require strict skin match & strict anti-clothing guard
            float nonFaceColorPass = smoothstep(0.18f, 0.68f, skinColorScore);
            float colorPass = mix(nonFaceColorPass, faceColorPass, faceWeight);

            // Strict human-only product: ZERO pixels outside humanRegion or personMask can ever be selected!
            mask = tightenedRegion * smoothstep(0.15f, 0.55f, personMask) * colorPass * antiClothGuard;

            // Auto exclude eyes, eyebrows & lips for crisp detail retention
            if (u.maskParams1.y > 0.5f) {
                mask *= (1.0f - anatomy.b);
            }
            if (u.maskParams1.z > 0.5f) {
                mask *= (1.0f - max(anatomy.g, anatomy.a));
            }
        } else {
            // Fallback when no face is detected: strictly stay inside Apple Vision person silhouette (zero background!)
            mask = smoothstep(0.35f, 0.75f, personMask) * skinColorScore * antiClothGuard;
        }
    }

    // Apply user's manual Mask + / Mask - brush overrides seamlessly (when Manual Mask is ON)
    if (u.maskParams2.z > 0.5f) {
        if (manual > 0.505f) {
            float addAmount = clamp((manual - 0.5f) * 2.0f, 0.0f, 1.0f);
            mask = max(mask, addAmount);
        } else if (manual < 0.495f) {
            float keepFactor = clamp(manual * 2.0f, 0.0f, 1.0f);
            mask *= keepFactor;
        }
    }

    skinMaskOut.write(float4(clamp(mask, 0.0f, 1.0f), 0.0f, 0.0f, 1.0f), gid);
}

// MARK: - Pass 2: Auto Acne Detection & Manual Spot Healing (Hilangkan Jerawat)

kernel void spotAndAutoAcneHeal(
    texture2d<float, access::sample> sourceTex     [[texture(0)]],
    texture2d<float, access::sample> skinMaskTex   [[texture(1)]],
    texture2d<float, access::write>  healedOut     [[texture(2)]],
    constant GPUSkinRetouchUniforms& u             [[buffer(0)]],
    constant GPUHealSpot*            spots         [[buffer(1)]],
    uint2 gid                                      [[thread_position_in_grid]]
) {
    uint w = healedOut.get_width();
    uint h = healedOut.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 size = float2(w, h);
    float2 uv = (float2(gid) + 0.5f) / size;
    float2 texel = 1.0f / size;

    float4 srcSample = sourceTex.sample(linSampler, uv);
    float3 color = srcSample.rgb;
    float skinMask = skinMaskTex.sample(linSampler, uv).r;

    // 1. Automatic Acne & Blemish Detection & Healing inside skin mask
    float autoStrength = u.smoothParams2.y;
    if (autoStrength > 0.005f && skinMask > 0.08f) {
        // Scale search radius relative to image resolution & user acne size slider
        float basePx = max(3.0f, min(size.x, size.y) * mix(0.0045f, 0.015f, u.smoothParams2.w));
        float2 r1 = texel * basePx;
        float2 r2 = texel * (basePx * 1.65f);

        // 8-direction ring sampling around potential blemish
        const float2 dirs[8] = {
            float2( 1.0f,  0.0f), float2( 0.7071f,  0.7071f),
            float2( 0.0f,  1.0f), float2(-0.7071f,  0.7071f),
            float2(-1.0f,  0.0f), float2(-0.7071f, -0.7071f),
            float2( 0.0f, -1.0f), float2( 0.7071f, -0.7071f)
        };

        float3 ringSum = float3(0.0f);
        float  ringWeightSum = 0.0f;
        float3 ringSqSum = float3(0.0f);

        for (int i = 0; i < 8; ++i) {
            float2 uv1 = clampUV(uv + dirs[i] * r1);
            float2 uv2 = clampUV(uv + dirs[i] * r2);

            float3 c1 = sourceTex.sample(linSampler, uv1).rgb;
            float3 c2 = sourceTex.sample(linSampler, uv2).rgb;
            float m1 = skinMaskTex.sample(linSampler, uv1).r;
            float m2 = skinMaskTex.sample(linSampler, uv2).r;

            // Prefer cleaner, non-reddish skin pixels in the surrounding ring
            float w1 = max(0.05f, m1) * (1.0f - clamp((c1.r - c1.g) * 0.8f, 0.0f, 0.45f));
            float w2 = max(0.05f, m2) * (1.0f - clamp((c2.r - c2.g) * 0.8f, 0.0f, 0.45f));

            ringSum += c1 * w1 + c2 * w2;
            ringSqSum += (c1 * c1) * w1 + (c2 * c2) * w2;
            ringWeightSum += (w1 + w2);
        }

        float3 ringMean = ringSum / max(ringWeightSum, 0.0001f);
        float3 ringVar  = max(ringSqSum / max(ringWeightSum, 0.0001f) - ringMean * ringMean, float3(0.0f));
        float ringFlatness = 1.0f - smoothstep(0.025f, 0.14f, length(sqrt(ringVar)));

        // Blemish signature:
        // (a) Local darkness drop (acne scar, blackhead, dark spot, pore pit)
        float centerLuma = luma709(color);
        float ringLuma   = luma709(ringMean);
        float darkDip    = max(0.0f, ringLuma - centerLuma);

        // (b) Local inflammation / redness spike (active red pimple / papule)
        float centerRedExcess = color.r - (color.g * 0.65f + color.b * 0.35f);
        float ringRedExcess   = ringMean.r - (ringMean.g * 0.65f + ringMean.b * 0.35f);
        float redSpike        = max(0.0f, centerRedExcess - ringRedExcess);

        // (c) Whitehead / small bright pustule surrounded by red or uniform skin
        float brightSpike = max(0.0f, centerLuma - ringLuma) * smoothstep(0.015f, 0.06f, redSpike + 0.01f);

        float sensitivity = u.smoothParams2.z;
        float redFocus = u.acneRednessFocus;
        float blemishEnergy = darkDip * (1.55f - redFocus * 0.35f)
                            + redSpike * (1.85f + redFocus * 1.45f)
                            + brightSpike * 0.75f;

        float threshLow  = mix(0.085f, 0.018f, sensitivity);
        float threshHigh = threshLow + mix(0.09f, 0.045f, sensitivity);
        float blemishProb = smoothstep(threshLow, threshHigh, blemishEnergy) * ringFlatness;

        // Reconstruct healthy skin tone while preserving subtle micro-grain from neighbor contrast
        float3 neighborOffset = sourceTex.sample(linSampler, clampUV(uv + float2(r1.x, -r1.y) * 0.85f)).rgb;
        float3 microGrain = (neighborOffset - ringMean) * 0.22f;
        float3 healedColor = clamp(ringMean + microGrain, 0.0f, 1.0f);

        float healAlpha = clamp(blemishProb * autoStrength * skinMask * 1.15f, 0.0f, 0.96f);
        color = mix(color, healedColor, healAlpha);
    }

    // 2. Manual Spot Healing Brush Strokes (User-clicked acne / mole / scar removal)
    int spotCount = min(u.manualSpotCount, 120);
    if (spotCount > 0) {
        float minDim = min(size.x, size.y);
        float2 aspect = size / minDim;
        float2 p = uv * aspect;

        for (int s = 0; s < spotCount; ++s) {
            float4 cr = spots[s].centerAndRadius;
            float2 cPos = cr.xy * aspect;
            float rad = max(cr.z, 0.002f);
            float dist = length(p - cPos);

            if (dist < rad * 1.25f) {
                float radialMask = 1.0f - smoothstep(rad * 0.35f, rad * 1.15f, dist);
                float strength = cr.w * radialMask;

                float2 srcOff = spots[s].sourceOffset.xy;
                float3 patchColor;

                if (length(srcOff) > 0.0005f) {
                    // Explicit clone-heal with local illumination matching
                    float2 srcUV = clampUV(uv + srcOff);
                    float3 srcPatch = sourceTex.sample(linSampler, srcUV).rgb;
                    float3 targetRing = (
                        sourceTex.sample(linSampler, clampUV(cr.xy + float2(rad, 0.0f) / aspect)).rgb +
                        sourceTex.sample(linSampler, clampUV(cr.xy - float2(rad, 0.0f) / aspect)).rgb +
                        sourceTex.sample(linSampler, clampUV(cr.xy + float2(0.0f, rad) / aspect)).rgb +
                        sourceTex.sample(linSampler, clampUV(cr.xy - float2(0.0f, rad) / aspect)).rgb
                    ) * 0.25f;
                    float3 sourceRing = (
                        sourceTex.sample(linSampler, clampUV(cr.xy + srcOff + float2(rad, 0.0f) / aspect)).rgb +
                        sourceTex.sample(linSampler, clampUV(cr.xy + srcOff - float2(rad, 0.0f) / aspect)).rgb +
                        sourceTex.sample(linSampler, clampUV(cr.xy + srcOff + float2(0.0f, rad) / aspect)).rgb +
                        sourceTex.sample(linSampler, clampUV(cr.xy + srcOff - float2(0.0f, rad) / aspect)).rgb
                    ) * 0.25f;
                    patchColor = clamp(srcPatch + (targetRing - sourceRing), 0.0f, 1.0f);
                } else {
                    // Automatic harmonic ring-guided texture healing (samples healthy perimeter)
                    float2 delta = (uv - cr.xy);
                    float3 ringCol = float3(0.0f);
                    float  wSum = 0.0f;
                    for (int k = 0; k < 12; ++k) {
                        float ang = float(k) * (6.2831853f / 12.0f);
                        float2 dir = float2(cos(ang), sin(ang));
                        float2 sampleUV = clampUV(cr.xy + (dir * rad * 1.28f) / aspect);
                        float3 sc = sourceTex.sample(linSampler, sampleUV).rgb;
                        // Weight perimeter pixels closer to current point slightly higher for gradient continuity
                        float align = max(0.25f, dot(normalize(delta + float2(1e-5f)), dir) * 0.5f + 0.65f);
                        ringCol += sc * align;
                        wSum += align;
                    }
                    float3 smoothBase = ringCol / max(wSum, 0.0001f);
                    // Borrow natural skin texture grain from an offset clean patch outside the spot radius
                    float2 texSrcUV = clampUV(uv + float2(rad * 1.45f, -rad * 0.85f) / aspect);
                    float2 texSrcBaseUV = clampUV(cr.xy + float2(rad * 1.45f, -rad * 0.85f) / aspect);
                    float3 textureDelta = sourceTex.sample(linSampler, texSrcUV).rgb -
                                          sourceTex.sample(linSampler, texSrcBaseUV).rgb;
                    patchColor = clamp(smoothBase + textureDelta * 0.45f, 0.0f, 1.0f);
                }

                color = mix(color, patchColor, clamp(strength, 0.0f, 1.0f));
            }
        }
    }

    healedOut.write(float4(color, srcSample.a), gid);
}

// MARK: - Pass 3: Separable Edge-Preserving Bilateral Filter (Frequency Separation Base)

kernel void bilateralSeparable(
    texture2d<float, access::sample> inputTex   [[texture(0)]],
    texture2d<float, access::write>  outputTex  [[texture(1)]],
    constant GPUBilateralParams&     params     [[buffer(0)]],
    uint2 gid                                   [[thread_position_in_grid]]
) {
    uint w = outputTex.get_width();
    uint h = outputTex.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSize = 1.0f / float2(w, h);
    float2 uv = (float2(gid) + 0.5f) / float2(w, h);

    float4 centerSample = inputTex.sample(linSampler, uv);
    float3 center = centerSample.rgb;

    int radius = clamp(params.radius, 1, 24);
    float invTwoSpatialSq = 1.0f / max(2.0f * params.spatialSigma * params.spatialSigma, 0.0001f);
    float invTwoRangeSq   = 1.0f / max(2.0f * params.rangeSigma * params.rangeSigma, 0.0001f);
    float2 axis = (params.horizontal != 0) ? float2(invSize.x, 0.0f) : float2(0.0f, invSize.y);

    float3 sum = center;
    float  wSum = 1.0f;

    for (int i = 1; i <= radius; ++i) {
        float fi = float(i);
        float spatialW = exp(-(fi * fi) * invTwoSpatialSq);
        float2 stepUV = axis * fi;

        float3 cPos = inputTex.sample(linSampler, clampUV(uv + stepUV)).rgb;
        float3 dPos = cPos - center;
        float rangePos = exp(-dot(dPos, dPos) * invTwoRangeSq);
        float wPos = spatialW * rangePos;

        float3 cNeg = inputTex.sample(linSampler, clampUV(uv - stepUV)).rgb;
        float3 dNeg = cNeg - center;
        float rangeNeg = exp(-dot(dNeg, dNeg) * invTwoRangeSq);
        float wNeg = spatialW * rangeNeg;

        sum  += cPos * wPos + cNeg * wNeg;
        wSum += wPos + wNeg;
    }

    outputTex.write(float4(sum / max(wSum, 0.0001f), centerSample.a), gid);
}

// MARK: - Pass 4: Master Skin Retouching, Skin Tone, Makeup & Split Composite

kernel void skinAndMakeupComposite(
    texture2d<float, access::sample> sourceTex      [[texture(0)]],
    texture2d<float, access::sample> healedTex      [[texture(1)]],
    texture2d<float, access::sample> fineBlurTex    [[texture(2)]],
    texture2d<float, access::sample> mediumBlurTex  [[texture(3)]],
    texture2d<float, access::sample> skinMaskTex    [[texture(4)]],
    texture2d<float, access::sample> anatomyMaskTex [[texture(5)]],
    texture2d<float, access::sample> makeupZoneTex  [[texture(6)]],
    texture2d<float, access::sample> eyeDetailTex   [[texture(7)]],
    texture2d<float, access::write>  finalOut       [[texture(8)]],
    constant GPUSkinRetouchUniforms& u              [[buffer(0)]],
    uint2 gid                                       [[thread_position_in_grid]]
) {
    uint w = finalOut.get_width();
    uint h = finalOut.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 size = float2(w, h);
    float2 uv = (float2(gid) + 0.5f) / size;

    float4 origSample = sourceTex.sample(linSampler, uv);

    float3 healed     = healedTex.sample(linSampler, uv).rgb;
    float3 fineBlur   = fineBlurTex.sample(linSampler, uv).rgb;
    float3 mediumBlur = mediumBlurTex.sample(linSampler, uv).rgb;
    float  skinMask   = skinMaskTex.sample(linSampler, uv).r;

    float4 anatomy    = anatomyMaskTex.sample(linSampler, uv); // R=face, G=lips, B=eyes+brows, A=teeth
    float4 makeupZone = makeupZoneTex.sample(linSampler, uv);  // R=blush, G=eyeshadow, B=underEye, A=contour/highlight
    float4 eyeDetail  = eyeDetailTex.sample(linSampler, uv);   // R=eyeInterior, G=eyebrows, B=eyeliner

    float3 color = healed;

    // =========================================================================
    // 1. SKIN SMOOTHING & FREQUENCY SEPARATION (PERBAIKI KULIT)
    // =========================================================================
    if (skinMask > 0.002f) {
        float overall      = u.smoothParams0.x;
        float fineAmt      = u.smoothParams0.y;
        float mediumAmt    = u.smoothParams0.z;
        float largeAmt     = u.smoothParams0.w;
        float preservePore = u.smoothParams1.x;
        float deShine      = u.smoothParams1.y;
        float redReduce    = u.smoothParams1.z;
        float wrinkleSoft  = u.smoothParams2.x;

        // Multi-scale frequency decomposition:
        // High frequency (natural micro-pores) = healed - fineBlur
        // Medium frequency (skin irregularities / blotches / wrinkles) = fineBlur - mediumBlur
        // Low frequency (broad illumination & skin hue) = mediumBlur
        float3 highFreq   = healed - fineBlur;
        float3 mediumFreq = fineBlur - mediumBlur;

        // Softly attenuate medium defects and wrinkles while keeping structure intact
        float medSuppression = clamp(overall * 0.65f + mediumAmt * 0.55f + wrinkleSoft * 0.45f, 0.0f, 0.95f);
        float fineSuppression = clamp(overall * 0.55f + fineAmt * 0.55f, 0.0f, 0.92f);

        // Clamp high-frequency spikes so micro-pores stay crisp while harsh blemishes stay smoothed
        float3 clampedPores = clamp(highFreq, float3(-0.045f), float3(0.045f));
        float poreRestore = mix(1.0f - fineSuppression, 1.0f, preservePore * 0.82f);

        float3 freqReconstructed = mediumBlur
                                 + mediumFreq * (1.0f - medSuppression)
                                 + clampedPores * poreRestore;

        // Large unevenness harmonization pulls broad shadows slightly closer to mediumBlur
        float3 skinSmooth = mix(healed, freqReconstructed, clamp(overall * 0.85f + largeAmt * 0.25f, 0.0f, 1.0f));

        // De-Shine / Oil Glare Reduction (suppress hot specular highlights on forehead, nose, cheeks)
        if (deShine > 0.005f) {
            float l = luma709(skinSmooth);
            float maxC = max(skinSmooth.r, max(skinSmooth.g, skinSmooth.b));
            float minC = min(skinSmooth.r, min(skinSmooth.g, skinSmooth.b));
            float sat = (maxC > 0.001f) ? (maxC - minC) / maxC : 0.0f;
            // Oily shine = high luminance + desaturated specular reflection
            float shineMask = smoothstep(0.66f, 0.92f, l) * (1.0f - smoothstep(0.18f, 0.48f, sat));
            float3 matteTarget = mix(skinSmooth, mediumBlur * 0.88f + u.meanSkinRGB.xyz * 0.12f, 0.65f);
            skinSmooth = mix(skinSmooth, matteTarget, shineMask * deShine * 0.78f);
        }

        // Reduce Redness / Erythema on skin
        if (redReduce > 0.005f) {
            float redExcess = max(0.0f, skinSmooth.r - max(skinSmooth.g, skinSmooth.b) * 1.12f);
            float redWeight = smoothstep(0.02f, 0.22f, redExcess) * redReduce;
            float3 calmed = float3(
                skinSmooth.r - redExcess * 0.42f,
                skinSmooth.g + redExcess * 0.14f,
                skinSmooth.b + redExcess * 0.06f
            );
            skinSmooth = mix(skinSmooth, calmed, redWeight);
        }

        // Even Skin Tone (harmonize skin chroma variance toward adaptive subject skin tone while preserving 3D luma)
        if (u.evenSkinTone > 0.005f) {
            float targetLuma = max(luma709(u.meanSkinRGB.xyz), 0.05f);
            float curLuma = luma709(skinSmooth);
            float3 idealChromaAtLuma = clamp(u.meanSkinRGB.xyz * (curLuma / targetLuma), 0.0f, 1.0f);
            // Only harmonize moderate deviations so natural shadows/lip borders stay authentic
            skinSmooth = mix(skinSmooth, idealChromaAtLuma, u.evenSkinTone * 0.34f);
        }

        // =====================================================================
        // 2. SKIN TONE & COLOR GRADING
        // =====================================================================
        // Warmth & Tint
        skinSmooth.r += u.warmth * 0.085f + u.tint * 0.045f;
        skinSmooth.g += u.warmth * 0.015f - u.tint * 0.045f;
        skinSmooth.b -= u.warmth * 0.095f - u.tint * 0.030f;

        // Rosy Glow
        if (u.toneParams0.w > 0.005f) {
            float3 rosy = float3(1.0f, 0.72f, 0.76f);
            skinSmooth = mix(skinSmooth, softLightBlend(clamp(skinSmooth, 0.0f, 1.0f), rosy), u.toneParams0.w * 0.28f);
        }

        // Golden Tan / Bronze
        if (u.toneParams1.x > 0.005f) {
            float3 bronze = float3(0.76f, 0.50f, 0.32f);
            skinSmooth = mix(skinSmooth, skinSmooth * mix(float3(1.0f), bronze * 1.18f, 0.65f), u.toneParams1.x * 0.45f);
        }

        // Brightness, Contrast & Saturation
        skinSmooth += u.toneParams0.x * 0.22f;
        skinSmooth = (skinSmooth - 0.5f) * (1.0f + u.toneParams0.y * 0.45f) + 0.5f;
        skinSmooth = adjustSaturation(skinSmooth, 1.0f + u.toneParams0.z * 0.55f);

        color = mix(color, clamp(skinSmooth, 0.0f, 1.0f), skinMask);
    }

    // Under-Eye Dark Circle Brightening (follows crescent under-eye mask directly)
    float underEyeAmt = u.smoothParams1.w;
    float underEyeMask = makeupZone.b * (1.0f - eyeDetail.r);
    if (underEyeAmt > 0.005f && underEyeMask > 0.01f) {
        // Lift shadows & neutralize bluish-purple dark circle tint with subtle warm peach corrector
        float l = luma709(color);
        float shadowBoost = (1.0f - smoothstep(0.20f, 0.78f, l)) * 0.14f + 0.04f;
        float3 peachCorrect = float3(shadowBoost * 1.15f, shadowBoost * 0.92f, shadowBoost * 0.62f);
        float3 smoothedUnderEye = mix(color, mediumBlur + peachCorrect, 0.42f) + peachCorrect * 0.58f;
        color = mix(color, clamp(smoothedUnderEye, 0.0f, 1.0f), underEyeMask * underEyeAmt * 0.78f);
    }

    // =========================================================================
    // 3. MAKEUP ENHANCEMENT (PERBAIKI MAKEUP)
    // =========================================================================

    // 3A. Cheek Blush (Perona Pipi)
    float blushInt = u.blushColorAndIntensity.w;
    float blushMask = makeupZone.r * skinMask;
    if (blushInt > 0.005f && blushMask > 0.005f) {
        float3 blushCol = u.blushColorAndIntensity.rgb;
        float3 softBlushed = softLightBlend(color, blushCol);
        float3 multBlushed = color * mix(float3(1.0f), blushCol * 1.15f, 0.72f);
        float3 blendedBlush = mix(softBlushed, multBlushed, 0.45f);
        color = mix(color, clamp(blendedBlush, 0.0f, 1.0f), blushMask * blushInt * 0.62f);
    }

    // 3B. Contour & Highlight (Sculpting Tulang Pipi, Hidung, Dahi)
    float contourInt = u.sculptParams.x;
    float highlightInt = u.sculptParams.y;
    if ((contourInt > 0.005f || highlightInt > 0.005f) && skinMask > 0.01f) {
        float sculptVal = makeupZone.a; // <0.5 contour, >0.5 highlight
        if (sculptVal < 0.49f && contourInt > 0.005f) {
            float cMask = clamp((0.5f - sculptVal) * 2.0f, 0.0f, 1.0f) * skinMask;
            float3 contourColor = color * float3(0.74f, 0.66f, 0.60f);
            color = mix(color, contourColor, cMask * contourInt * 0.55f);
        } else if (sculptVal > 0.51f && highlightInt > 0.005f) {
            float hMask = clamp((sculptVal - 0.5f) * 2.0f, 0.0f, 1.0f) * skinMask;
            float3 pearlGlow = clamp(color + float3(0.18f, 0.16f, 0.14f) * (0.4f + luma709(color)), 0.0f, 1.0f);
            color = mix(color, pearlGlow, hMask * highlightInt * 0.52f);
        }
    }

    // 3C. Eyeshadow (Kelopak Mata Atas)
    float shadowInt = u.eyeshadowColorAndIntensity.w;
    float shadowMask = makeupZone.g * (1.0f - eyeDetail.r);
    if (shadowInt > 0.005f && shadowMask > 0.005f) {
        float3 shCol = u.eyeshadowColorAndIntensity.rgb;
        float3 shadowed = mix(softLightBlend(color, shCol), color * mix(float3(1.0f), shCol * 1.1f, 0.78f), 0.52f);
        color = mix(color, clamp(shadowed, 0.0f, 1.0f), shadowMask * shadowInt * 0.68f);
    }

    // 3D. Eyeliner / Upper Lash Line Definition
    float linerInt = u.eyeMakeupParams.z;
    float linerMask = eyeDetail.b;
    if (linerInt > 0.005f && linerMask > 0.005f) {
        float3 linerCol = color * float3(0.18f, 0.16f, 0.18f);
        color = mix(color, linerCol, linerMask * linerInt * 0.82f);
    }

    // 3E. Eye Brightening & Iris Clarity (Sclera Whitening + Sharp Catchlight)
    float eyeBright = u.eyeMakeupParams.x;
    float irisClar  = u.eyeMakeupParams.y;
    float eyeMask   = eyeDetail.r;
    if ((eyeBright > 0.005f || irisClar > 0.005f) && eyeMask > 0.01f) {
        float3 eyeCol = color;
        float eyeLuma = luma709(eyeCol);

        // Brighten sclera (white of the eye) & reduce yellow/red bloodshot veins
        if (eyeBright > 0.005f) {
            float scleraWeight = smoothstep(0.32f, 0.68f, eyeLuma);
            float3 whiterSclera = mix(adjustSaturation(eyeCol, 0.55f), float3(min(1.0f, eyeLuma + 0.16f)), 0.55f);
            eyeCol = mix(eyeCol, whiterSclera, scleraWeight * eyeBright * 0.65f);
            // Subtle lift for overall eye sparkle
            eyeCol = clamp(eyeCol * (1.0f + eyeBright * 0.09f), 0.0f, 1.0f);
        }

        // Iris Clarity via local high-pass detail sharpening
        if (irisClar > 0.005f) {
            float3 eyeDetailDelta = healed - fineBlur;
            float irisWeight = 1.0f - smoothstep(0.55f, 0.82f, eyeLuma);
            eyeCol = clamp(eyeCol + eyeDetailDelta * (irisClar * 1.85f), 0.0f, 1.0f);
            eyeCol = mix(eyeCol, adjustSaturation(eyeCol, 1.0f + irisClar * 0.35f), irisWeight * 0.65f);
        }

        color = mix(color, eyeCol, eyeMask);
    }

    // 3F. Eyebrow Grooming & Definition
    float browInt = u.eyeMakeupParams.w;
    float browMask = eyeDetail.g;
    if (browInt > 0.005f && browMask > 0.01f) {
        float3 browSharp = clamp(color + (healed - fineBlur) * (browInt * 1.15f), 0.0f, 1.0f);
        // Deepen darker hair strands selectively without staining underlying skin
        float hairWeight = 1.0f - smoothstep(0.28f, 0.65f, luma709(color));
        float3 deepened = browSharp * mix(1.0f, 0.72f, browInt * hairWeight);
        color = mix(color, deepened, browMask * 0.85f);
    }

    // 3G. Lips Enhancement (Lipstick Color, Lip Smoothing & Gloss)
    float lipMask = anatomy.g;
    float lipInt = u.lipColorAndIntensity.w;
    float lipGloss = u.lipFinish.x;
    float lipSmooth = u.lipFinish.y;
    if (lipMask > 0.01f && (lipInt > 0.005f || lipGloss > 0.005f || lipSmooth > 0.005f)) {
        float3 lipCol = mix(color, fineBlur, lipSmooth * 0.48f);

        if (lipInt > 0.005f) {
            float3 targetLip = u.lipColorAndIntensity.rgb;
            // Preserve natural lip crease shading while tinting pigment richly
            float lipLuma = luma709(lipCol);
            float targetLuma = max(luma709(targetLip), 0.08f);
            float3 tinted = mix(
                softLightBlend(lipCol, targetLip),
                clamp(targetLip * (lipLuma / targetLuma) * 0.88f + targetLip * 0.12f, 0.0f, 1.0f),
                0.55f
            );
            lipCol = mix(lipCol, tinted, lipInt * 0.82f);
        }

        if (lipGloss > 0.005f) {
            // Enhance natural specular highlights on full curve of lips
            float l = luma709(color);
            float glossSpec = smoothstep(0.46f, 0.82f, l);
            lipCol = clamp(lipCol + float3(0.28f, 0.24f, 0.25f) * glossSpec * lipGloss, 0.0f, 1.0f);
        }

        color = mix(color, clamp(lipCol, 0.0f, 1.0f), lipMask);
    }

    // 3H. Teeth Whitening (Inner Mouth Area)
    float teethAmt = u.lipFinish.z;
    float teethMask = anatomy.a;
    if (teethAmt > 0.005f && teethMask > 0.01f) {
        float l = luma709(color);
        // Restrict to bright enamel pixels (ignore dark oral cavity & tongue)
        float enamelWeight = smoothstep(0.36f, 0.62f, l) * (1.0f - smoothstep(0.18f, 0.42f, color.r - color.g));
        float3 whitened = adjustSaturation(color, mix(1.0f, 0.35f, teethAmt));
        whitened = clamp(whitened + float3(0.11f, 0.11f, 0.13f) * teethAmt, 0.0f, 1.0f);
        color = mix(color, whitened, teethMask * enamelWeight * 0.88f);
    }

    finalOut.write(float4(clamp(color, 0.0f, 1.0f), origSample.a), gid);
}

// MARK: - Pass 5: AI Beauty Face Sculpt (RBF Landmark Warp), 3D Studio Relight, Glass Glow & Split View

struct GPUFaceWarpAnchor {
    float4 faceCenterAndSize;   // x=cx, y=cy, z=width, w=height
    float4 leftEyeAndRadius;    // x=lx, y=ly, z=eyeRadius
    float4 rightEyeAndChin;     // x=rx, y=ry, z=chinX, w=chinY
    float4 noseAndMouth;        // x=noseX, y=noseY, z=mouthX, w=mouthY
    float4 mouthCorners;        // x=leftCornerX, y=leftCornerY, z=rightCornerX, w=rightCornerY
};

struct GPUAIBeautyUniforms {
    float4 reshapeParams0;      // x=slimFace, y=eyeEnlarge, z=noseSlim, w=chinSculpt
    float4 reshapeParams1;      // x=smileLift, y=studioRelight, z=glassSkinGlow, w=smartDetailClarity
    float4 overlayParams;       // x=showMaskOverlay, y=maskOverlayOpacity, z=splitPosition
    int    compareMode;         // 0=edited, 1=split, 2=before
    int    faceCount;
    int    pad0;
    int    pad1;
};

/// Smooth local radial displacement (inverse warp: pulls pixels from target toward source).
inline float2 localPushWarp(float2 p, float2 origin, float2 direction, float radius, float strength) {
    float dist = length(p - origin);
    if (dist >= radius || radius <= 1e-5f || abs(strength) <= 1e-5f) return float2(0.0f);
    float normD = dist / radius;
    float falloff = (1.0f - normD * normD);
    falloff = falloff * falloff;
    // Inverse sampling moves lookup UV opposite to desired visual displacement
    return -direction * (falloff * strength);
}

/// Smooth radial scale (eye enlarge): strength > 0 enlarges region around center.
inline float2 localScaleWarp(float2 p, float2 center, float radius, float strength) {
    float2 d = p - center;
    float dist = length(d);
    if (dist >= radius || radius <= 1e-5f || abs(strength) <= 1e-5f) return float2(0.0f);
    float normD = dist / radius;
    float factor = (1.0f - normD * normD);
    factor = factor * factor;
    return -d * (factor * strength);
}

kernel void aiBeautyReshapeAndFinish(
    texture2d<float, access::sample> sourceTex     [[texture(0)]],
    texture2d<float, access::sample> compositedTex [[texture(1)]],
    texture2d<float, access::sample> fineBlurTex   [[texture(2)]],
    texture2d<float, access::sample> skinMaskTex   [[texture(3)]],
    texture2d<float, access::write>  finalOut      [[texture(4)]],
    constant GPUAIBeautyUniforms&    ai            [[buffer(0)]],
    constant GPUFaceWarpAnchor*      faces         [[buffer(1)]],
    uint2 gid                                      [[thread_position_in_grid]]
) {
    uint w = finalOut.get_width();
    uint h = finalOut.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 size = float2(w, h);
    float2 uv = (float2(gid) + 0.5f) / size;

    float4 origSample = sourceTex.sample(linSampler, uv);

    // Compare mode: Before Only
    if (ai.compareMode == 2) {
        finalOut.write(origSample, gid);
        return;
    }

    // Compare mode: Split Vertical (left side = original before retouch & reshape)
    if (ai.compareMode == 1) {
        float splitX = ai.overlayParams.z;
        float dividerWidth = max(1.5f / size.x, 0.0012f);
        if (abs(uv.x - splitX) < dividerWidth) {
            finalOut.write(float4(1.0f, 1.0f, 1.0f, 1.0f), gid);
            return;
        }
        if (uv.x < splitX) {
            finalOut.write(origSample, gid);
            return;
        }
    }

    // 1. Compute smooth landmark-guided AI Face Sculpt inverse UV displacement
    float2 warpedUV = uv;
    float slimFace   = ai.reshapeParams0.x;
    float eyeEnlarge = ai.reshapeParams0.y;
    float noseSlim   = ai.reshapeParams0.z;
    float chinSculpt = ai.reshapeParams0.w;
    float smileLift  = ai.reshapeParams1.x;

    bool hasWarp = (slimFace > 0.004f || eyeEnlarge > 0.004f || noseSlim > 0.004f || chinSculpt > 0.004f || smileLift > 0.004f);
    int faceCount = min(ai.faceCount, 4);

    if (hasWarp && faceCount > 0) {
        float minDim = min(size.x, size.y);
        float2 aspect = size / minDim;
        float2 p = uv * aspect;
        float2 totalDelta = float2(0.0f);

        for (int f = 0; f < faceCount; ++f) {
            GPUFaceWarpAnchor fa = faces[f];
            float fw = fa.faceCenterAndSize.z;
            float fh = fa.faceCenterAndSize.w;
            if (fw < 0.01f || fh < 0.01f) continue;

            float2 faceC = fa.faceCenterAndSize.xy * aspect;
            float faceScale = max(fw * aspect.x, fh * aspect.y);

            // A. Slim Face / V-Line Jaw (pull left & right cheek/jaw contours gently inward)
            if (slimFace > 0.004f) {
                float2 leftCheek  = (fa.faceCenterAndSize.xy + float2(-fw * 0.44f, fh * 0.14f)) * aspect;
                float2 rightCheek = (fa.faceCenterAndSize.xy + float2( fw * 0.44f, fh * 0.14f)) * aspect;
                float2 leftJaw    = (fa.faceCenterAndSize.xy + float2(-fw * 0.34f, fh * 0.34f)) * aspect;
                float2 rightJaw   = (fa.faceCenterAndSize.xy + float2( fw * 0.34f, fh * 0.34f)) * aspect;
                float2 targetMid  = (fa.faceCenterAndSize.xy + float2(0.0f, fh * 0.18f)) * aspect;

                float rCheek = faceScale * 0.38f;
                float rJaw   = faceScale * 0.32f;
                float str    = slimFace * faceScale * 0.068f;

                totalDelta += localPushWarp(p, leftCheek,  normalize(targetMid - leftCheek),  rCheek, str);
                totalDelta += localPushWarp(p, rightCheek, normalize(targetMid - rightCheek), rCheek, str);
                totalDelta += localPushWarp(p, leftJaw,    normalize(targetMid - leftJaw),    rJaw,   str * 0.92f);
                totalDelta += localPushWarp(p, rightJaw,   normalize(targetMid - rightJaw),   rJaw,   str * 0.92f);
            }

            // B. Eye Enlarge (symmetric natural radial magnification centered on each eye)
            if (eyeEnlarge > 0.004f) {
                float2 lEye = fa.leftEyeAndRadius.xy * aspect;
                float2 rEye = fa.rightEyeAndChin.xy * aspect;
                float eyeR = max(fa.leftEyeAndRadius.z * aspect.x * 2.15f, faceScale * 0.14f);
                float eyeStr = eyeEnlarge * 0.24f;
                totalDelta += localScaleWarp(p, lEye, eyeR, eyeStr);
                totalDelta += localScaleWarp(p, rEye, eyeR, eyeStr);
            }

            // C. Nose Slim (pull left & right nose wings gently toward nose axis)
            if (noseSlim > 0.004f) {
                float2 noseC = fa.noseAndMouth.xy * aspect;
                float2 noseL = (fa.noseAndMouth.xy + float2(-fw * 0.11f, fh * 0.02f)) * aspect;
                float2 noseR = (fa.noseAndMouth.xy + float2( fw * 0.11f, fh * 0.02f)) * aspect;
                float noseRRad = faceScale * 0.15f;
                float noseStr = noseSlim * faceScale * 0.032f;
                totalDelta += localPushWarp(p, noseL, normalize(noseC - noseL), noseRRad, noseStr);
                totalDelta += localPushWarp(p, noseR, normalize(noseC - noseR), noseRRad, noseStr);
            }

            // D. V-Chin Sculpt (gentle upward & inward taper at chin tip)
            if (chinSculpt > 0.004f) {
                float2 chinP = fa.rightEyeAndChin.zw * aspect;
                float chinRad = faceScale * 0.26f;
                float chinStr = chinSculpt * faceScale * 0.042f;
                totalDelta += localPushWarp(p, chinP, normalize(faceC - chinP), chinRad, chinStr);
            }

            // E. Smile Lift (subtly elevate mouth corners upward and outward)
            if (smileLift > 0.004f) {
                float2 ml = fa.mouthCorners.xy * aspect;
                float2 mr = fa.mouthCorners.zw * aspect;
                float mRad = faceScale * 0.13f;
                float mStr = smileLift * faceScale * 0.024f;
                totalDelta += localPushWarp(p, ml, normalize(float2(-0.35f, -1.0f)), mRad, mStr);
                totalDelta += localPushWarp(p, mr, normalize(float2( 0.35f, -1.0f)), mRad, mStr);
            }
        }

        warpedUV = clampUV((p + totalDelta) / aspect);
    }

    float4 compSample = compositedTex.sample(linSampler, warpedUV);
    float3 color = compSample.rgb;
    float skinMask = skinMaskTex.sample(linSampler, warpedUV).r;

    // 2. AI Studio 3D Relighting (Balanced Soft Key-Fill on Face)
    float studioRelight = ai.reshapeParams1.y;
    if (studioRelight > 0.005f && faceCount > 0) {
        float faceLightField = 0.0f;
        for (int f = 0; f < faceCount; ++f) {
            float4 fc = faces[f].faceCenterAndSize;
            if (fc.z < 0.01f || fc.w < 0.01f) continue;
            float2 d = (warpedUV - fc.xy) / max(fc.zw * float2(0.75f, 0.85f), float2(0.02f));
            float radial = exp(-dot(d, d) * 1.15f);
            faceLightField = max(faceLightField, radial);
        }
        float l = luma709(color);
        // Lift facial shadows more than bright highlights to preserve highlight rolloff
        float shadowCurve = (1.0f - smoothstep(0.32f, 0.88f, l));
        float lift = faceLightField * (0.04f + shadowCurve * 0.13f) * studioRelight;
        color = clamp(color * (1.0f + lift * 1.35f) + float3(lift * 0.30f, lift * 0.27f, lift * 0.23f), 0.0f, 1.0f);
    }

    // 3. AI Korean Glass Skin Dewy Glow (Subtle Translucent Specular Radiance on Skin)
    float glassGlow = ai.reshapeParams1.z;
    if (glassGlow > 0.005f && skinMask > 0.02f) {
        float3 softGlow = fineBlurTex.sample(linSampler, warpedUV).rgb;
        float l = luma709(softGlow);
        float glowBand = smoothstep(0.42f, 0.84f, l);
        float3 screenBloom = 1.0f - (1.0f - color) * (1.0f - softGlow * 0.38f);
        color = mix(color, clamp(screenBloom, 0.0f, 1.0f), skinMask * glowBand * glassGlow * 0.58f);
    }

    // 4. AI Smart Detail Clarity (Crisp Eyes, Lashes, Brows & Hair while keeping Skin Smooth)
    float smartClarity = ai.reshapeParams1.w;
    if (smartClarity > 0.005f) {
        float3 fineRef = fineBlurTex.sample(linSampler, warpedUV).rgb;
        float3 detail = color - fineRef;
        float nonSkinWeight = 1.0f - skinMask * 0.85f;
        color = clamp(color + detail * (smartClarity * 0.95f * nonSkinWeight), 0.0f, 1.0f);
    }

    // 5. Skin Mask Rubylith Overlay (drawn on top of final warped view)
    if (ai.overlayParams.x > 0.5f) {
        float3 overlayTint = float3(1.0f, 0.24f, 0.46f);
        color = mix(color, overlayTint, skinMask * ai.overlayParams.y);
    }

    finalOut.write(float4(clamp(color, 0.0f, 1.0f), compSample.a), gid);
}
