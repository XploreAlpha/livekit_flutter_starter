#version 320 es
// ⭐⭐ 由官方 LiveKit Aura(React 版)移植到 Flutter
//    源: livekit/components-js · packages/shadcn/components/agents-ui/agent-audio-visualizer-aura.tsx
//    移植要点:
//      ① Shadertoy 约定(mainImage/uTime/uSize) ⇒ Flutter runtime_effect 约定
//      ② uniform 用 **uniform block**(std140)⇒ 才能过 SPIR-V 编译
//         (裸 uniform 在 Vulkan 规则下非法:"non-opaque uniforms outside a block")
//      ③ uSize → uSize ; uTime → uTime
precision highp float;

// ⭐⭐ **自带 FlutterFragCoord**(不用 #include <flutter/runtime_effect.glsl>)
//   原因:那个 include 依赖编译期宏 IMPELLER_GRAPHICS_BACKEND / SKIA_GRAPHICS_BACKEND,
//   而 `flutter_gpu_shaders` 调 impellerc 时**不会**传这个 define
//   ⇒ include 会走到 `#error "Runtime effect builtins are not supported..."`
//   (实测:包调用时报 3 个错)
//
// ⚠️ Impeller 的 fragment shader 用 `_fragCoord` 这个 varying;Skia 用 gl_FragCoord。
//   这里**同时**提供两种写法 ⇒ 两个后端都能编。
#ifdef IMPELLER_GRAPHICS_BACKEND
in vec2 _fragCoord;
vec2 FlutterFragCoord() { return _fragCoord; }
#else
vec2 FlutterFragCoord() { return gl_FragCoord.xy; }
#endif

// ── uniform(对应 React 端 ReactShaderToy 的 uniforms 参数表)──
// ⭐⭐ **必须用裸 uniform,不能用 uniform block**:
//   实测 impellerc 报 "SkSL does not support UBOs or SSBOs"
//   ⇒ Android 的 4 个 runtime stage 里包含 `--sksl` ⇒ UBO 不行
//   ⇒ 裸 uniform 在 GLES/Vulkan 下也合法(Flutter 官方 stretch_effect.frag 就是这么写的)
uniform vec2  uSize;        // 0  画布尺寸(px)
uniform float uTime;        // 1  动画时间(秒)
uniform float uSpeed;       // 2  极光波速度
uniform float uBlur;        // 3  边缘柔和度
uniform float uScale;       // 4  形状缩放
uniform float uShape;       // 5  形状类型: 1=圆 2=线
uniform float uFrequency;   // 6  波频率
uniform float uAmplitude;   // 7  湍流振幅
uniform float uBloom;       // 8  光晕
uniform float uMix;         // 9  亮度 0-1
uniform float uSpacing;     // 10 层间颜色变化
uniform float uColorShift;  // 11 调色板偏移
uniform float uVariance;    // 12 层间颜色变化
uniform float uSmoothing;   // 13 平滑度
uniform float uMode;        // 14 显示模式: 0=深色 1=浅色
uniform vec3  uColor;       // 15 主色

out vec4 fragColor;

const float TAU = 6.283185;

// Noise for dithering
vec2 randFibo(vec2 p) {
  p = fract(p * vec2(443.897, 441.423));
  p += dot(p, p.yx + 19.19);
  return fract((p.xx + p.yx) * p.xy);
}

// Tonemap
vec3 Tonemap(vec3 x) {
  x *= 4.0;
  return x / (1.0 + x);
}

// Luma for alpha
float luma(vec3 color) {
  return dot(color, vec3(0.299, 0.587, 0.114));
}

// RGB to HSV
vec3 rgb2hsv(vec3 c) {
  vec4 K = vec4(0.0, -1.0 / 3.0, 2.0 / 3.0, -1.0);
  vec4 p = mix(vec4(c.bg, K.wz), vec4(c.gb, K.xy), step(c.b, c.g));
  vec4 q = mix(vec4(p.xyw, c.r), vec4(c.r, p.yzx), step(p.x, c.r));
  float d = q.x - min(q.w, q.y);
  float e = 1.0e-10;
  return vec3(abs(q.z + (q.w - q.y) / (6.0 * d + e)), d / (q.x + e), q.x);
}

// HSV to RGB
vec3 hsv2rgb(vec3 c) {
  vec4 K = vec4(1.0, 2.0 / 3.0, 1.0 / 3.0, 3.0);
  vec3 p = abs(fract(c.xxx + K.xyz) * 6.0 - K.www);
  return c.z * mix(K.xxx, clamp(p - K.xxx, 0.0, 1.0), c.y);
}

// SDF shapes
float sdCircle(vec2 st, float r) {
  return length(st) - r;
}

float sdLine(vec2 p, float r) {
  float halfLen = r * 2.0;
  vec2 a = vec2(-halfLen, 0.0);
  vec2 b = vec2(halfLen, 0.0);
  vec2 pa = p - a;
  vec2 ba = b - a;
  float h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0);
  return length(pa - ba * h);
}

float getSdf(vec2 st) {
  if(uShape == 1.0) return sdCircle(st, uScale);
  else if(uShape == 2.0) return sdLine(st, uScale);
  return sdCircle(st, uScale); // Default
}

vec2 turb(vec2 pos, float t, float it) {
  // Initial rotation matrix for swirl direction
  mat2 rotation = mat2(0.6, -0.25, 0.25, 0.9);
  // Secondary rotation applied each iteration (approx 53 degree rotation)
  mat2 layerRotation = mat2(0.6, -0.8, 0.8, 0.6);

  float frequency = mix(2.0, 15.0, uFrequency);
  float amplitude = uAmplitude;
  float frequencyGrowth = 1.4;
  float animTime = t * 0.1 * uSpeed;

  const int LAYERS = 4;
  for(int i = 0; i < LAYERS; i++) {
    // Calculate wave displacement for this layer
    vec2 rotatedPos = pos * rotation;
    vec2 wave = sin(frequency * rotatedPos + float(i) * animTime + it);

    // Apply displacement along rotation direction
    pos += (amplitude / frequency) * rotation[0] * wave;

    // Evolve parameters for next layer
    rotation *= layerRotation;
    amplitude *= mix(1.0, max(wave.x, wave.y), uVariance);
    frequency *= frequencyGrowth;
  }

  return pos;
}

const float ITERATIONS = 36.0;

// Light mode: opacity multiplier for the resting look, and how much of the aura remains at the
// dimmest point of a pulse (0-1)
const float LIGHT_MODE_OPACITY = 1.5;
const float LIGHT_MODE_MIN_FADE = 0.5;

void main() {
  vec2 fragCoord = FlutterFragCoord();
  vec2 uv = fragCoord / uSize.xy;

  vec3 pp = vec3(0.0);
  vec3 bloom = vec3(0.0);
  float t = uTime * 0.5;
  vec2 pos = uv - 0.5;

  vec2 prevPos = turb(pos, t, 0.0 - 1.0 / ITERATIONS);
  float spacing = mix(1.0, TAU, uSpacing);

  for(float i = 1.0; i < ITERATIONS + 1.0; i++) {
    float iter = i / ITERATIONS;
    vec2 st = turb(pos, t, iter * spacing);
    float d = abs(getSdf(st));
    float pd = distance(st, prevPos);
    prevPos = st;
    float dynamicBlur = exp2(pd * 2.0 * 1.4426950408889634) - 1.0;
    float ds = smoothstep(0.0, uBlur * 0.05 + max(dynamicBlur * uSmoothing, 0.001), d);

    // Shift color based on iteration using uColorScale
    vec3 color = uColor;
    if(uColorShift > 0.01) {
      vec3 hsv = rgb2hsv(color);
      // Shift hue by iteration
      hsv.x = fract(hsv.x + (1.0 - iter) * uColorShift * 0.3);
      color = hsv2rgb(hsv);
    }

    float invd = 1.0 / max(d + dynamicBlur, 0.001);
    pp += (ds - 1.0) * color;
    bloom += clamp(invd, 0.0, 250.0) * color;
  }

  pp *= 1.0 / ITERATIONS;

  vec3 color;

  // Dark mode (default)
  if(uMode < 0.5) {
    // use bloom effect
    bloom = bloom / (bloom + 2e4);
    color = (-pp + bloom * 3.0 * uBloom) * 1.2;
    color += (randFibo(fragCoord).x - 0.5) / 255.0;
    color = Tonemap(color);
    float alpha = luma(color) * uMix;
    fragColor = vec4(color * uMix, alpha);
  }

  // Light mode
  else {
    // no bloom effect
    color = -pp;
    color += (randFibo(fragCoord).x - 0.5) / 255.0;

    // Preserve hue by tone mapping brightness only
    float brightness = length(color);
    vec3 direction = brightness > 0.0 ? color / brightness : color;

    // Reinhard on brightness
    float factor = 2.0;
    float mappedBrightness = (brightness * factor) / (1.0 + brightness * factor);
    color = direction * mappedBrightness;

    // Boost saturation to compensate for white background bleed-through
    // When alpha < 1.0, white bleeds through making colors look desaturated
    // So we increase saturation to maintain vibrant appearance
    float gray = dot(color, vec3(0.2, 0.5, 0.1));
    float saturationBoost = 3.0;
    color = mix(vec3(gray), color, saturationBoost);

    // Clamp between 0-1
    color = clamp(color, 0.0, 1.0);

    // Fixed opacity: higher brightness would darken the aura past its resting look, and lower
    // brightness alone would let the light background through and wash the color out
    float alpha = mappedBrightness * LIGHT_MODE_OPACITY;

    // Dimmer moments in a pulse (uMix < 1.0) fade toward the background instead. Scaling color and
    // alpha together blends the resting look with the background (the canvas composites as
    // premultiplied alpha), so it gets lighter without shifting hue. Resting states keep fade = 1.0.
    float fade = mix(LIGHT_MODE_MIN_FADE, 1.0, smoothstep(0.5, 1.0, uMix));
    fragColor = vec4(color * fade, alpha * fade);
  }
}