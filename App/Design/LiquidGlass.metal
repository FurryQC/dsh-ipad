// 液态玻璃片元着色器（自写，未复制任何第三方代码；LiquidGlassKit 无 LICENSE，只参考思路）。
//
// 关键点：着色器的输入层比卡片本身大一圈（bleed），所以边缘那一圈可以去采样
// 卡片**外面**的真实画面 —— 这才是"周围有折射"；内部保持清晰不模糊；
// 采样坐标一律 clamp 在层内，绝不采到透明像素，所以不会有黑边。
//
// 坐标约定：position 是「外扩层」坐标；卡片矩形位于 (bleed, bleed) 起、尺寸 size。

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>

using namespace metal;

// 圆角矩形 SDF：卡片局部坐标 c（卡片中心为原点），hs = 半尺寸。
static float dshLiquidGlassSDF(float2 c, float2 hs, float r) {
    float2 q = abs(c) - (hs - float2(r));
    return length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

static float dshLiquidGlassHash(float2 p) {
    return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
}

[[ stitchable ]] half4 dshLiquidGlass(float2 position,
                                      SwiftUI::Layer layer,
                                      float2 size,          // 卡片尺寸
                                      float bleed,          // 卡片四周外扩的像素
                                      float radius,         // 卡片圆角
                                      float refraction,     // 边缘折射强度 0...1
                                      float dispersion,     // 色散强度 0...1
                                      float noiseAmount,    // 噪点 0...1
                                      half4 tint,           // 染色
                                      float tintAmount,     // 染色浓度 0...1
                                      float strength) {     // 高光强度 0...1
    float2 cardOrigin = float2(bleed, bleed);
    float2 hs = max(size * 0.5, float2(1.0));
    float2 local = position - cardOrigin - hs;      // 卡片局部坐标（中心为原点）
    float d = dshLiquidGlassSDF(local, hs, radius);

    // 卡片外：完全透明，不画任何东西（也不会遮住背后的内容）。
    float cover = 1.0 - smoothstep(-1.0, 1.0, d);
    if (cover <= 0.001) {
        return half4(0.0);
    }

    // 内侧到边界的距离；rim 是发生弯折的窄带宽度。
    float depth = max(-d, 0.0);
    float rim = clamp(min(hs.x, hs.y) * 0.18, 10.0, 30.0);
    float t = clamp(depth / rim, 0.0, 1.0);         // 0=最外缘 1=进入内部

    // 外法线（SDF 的数值梯度，圆角处也连续）。
    float e = 1.0;
    float2 grad = float2(dshLiquidGlassSDF(local + float2(e, 0.0), hs, radius) - dshLiquidGlassSDF(local - float2(e, 0.0), hs, radius),
                         dshLiquidGlassSDF(local + float2(0.0, e), hs, radius) - dshLiquidGlassSDF(local - float2(0.0, e), hs, radius));
    float2 n = grad / max(length(grad), 1e-4);

    // 折射：把边缘附近往里采样，位移朝**外**（采到卡片外面的真实画面），
    // 越贴边位移越大，进入内部迅速衰减到 0 —— 中央保持清晰。
    float bendPx = clamp(refraction, 0.0, 1.0) * bleed * 0.85 * pow(1.0 - t, 1.7);
    float2 samplePos = position + n * bendPx;

    // 色散只发生在边缘带里，沿法线错开 R/B 通道。
    float dispPx = clamp(dispersion, 0.0, 1.0) * 1.4 * (1.0 - t);
    float2 sampleR = position + n * (bendPx + dispPx);
    float2 sampleB = position + n * (bendPx - dispPx);

    // 一律 clamp 在层内：越界会采到透明像素，那就是黑边。
    float2 layerMax = max(size + cardOrigin * 2.0 - float2(1.0), float2(1.0));
    float2 pR = clamp(sampleR, float2(0.0), layerMax);
    float2 pG = clamp(samplePos, float2(0.0), layerMax);
    float2 pB = clamp(sampleB, float2(0.0), layerMax);

    half4 sR = layer.sample(pR);
    half4 sG = layer.sample(pG);
    half4 sB = layer.sample(pB);

    // 还原成非预乘，才好拼通道；alpha 取中间通道的。
    half3 rgbR = sR.rgb / max(sR.a, half(0.001));
    half3 rgbG = sG.rgb / max(sG.a, half(0.001));
    half3 rgbB = sB.rgb / max(sB.a, half(0.001));
    half3 col = half3(rgbR.r, rgbG.g, rgbB.b);

    // 层本身是"整块背板"，只要有画面 alpha 就该是 1；这里保底透明区域用中间通道。
    half baseAlpha = sG.a;

    // 染色。
    half3 tintRGB = tint.rgb / max(tint.a, half(0.001));
    col = mix(col, tintRGB, half(clamp(tintAmount, 0.0, 1.0)));

    // 光照：只加亮，不压暗（压暗就是黑边的来源）。
    float3 lightDir = normalize(float3(-0.42, -0.78, 0.46));
    float facing = saturate(dot(float3(n.x, n.y, 0.0), lightDir));

    // 最外 1 像素的亮线，左上更亮。
    float rimLine = exp(-pow(depth / 1.6, 2.0));
    float rimLight = rimLine * (0.10 + 0.34 * pow(facing, 1.4)) * (0.5 + 0.5 * clamp(strength, 0.0, 1.0));

    // 左上角那条弧形反光（很淡，宽一点）。
    float2 uv = clamp((position - cardOrigin) / max(size, float2(1.0)), float2(0.0), float2(1.0));
    float arc = saturate(1.0 - (uv.x * 0.75 + uv.y * 0.5));
    float arcLight = pow(arc, 3.0) * 0.10 * clamp(strength, 0.0, 1.0);

    col += half3(rimLight + arcLight);

    // 极轻噪点，压一压带状。
    float grain = (dshLiquidGlassHash(position) - 0.5) * clamp(noiseAmount, 0.0, 1.0) * 0.05;
    col += half3(grain);

    col = clamp(col, half3(0.0), half3(1.0));

    // 输出预乘：玻璃是不透明透镜，alpha 恒 1（只在圆角软边上收边）。
    half outAlpha = clamp(cover, 0.0, 1.0) * clamp(baseAlpha, half(0.0), half(1.0));
    if (outAlpha <= 0.001) {
        return half4(0.0);
    }
    half3 premultiplied = col * outAlpha;
    return half4(premultiplied, outAlpha);
}
