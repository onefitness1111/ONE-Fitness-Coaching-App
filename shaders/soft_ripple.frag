#include <flutter/runtime_effect.glsl>

// Engine sets uSize to the bound texture and uTexture to the filter input.
uniform vec2 uSize;
uniform float uProgress;
uniform float uStrength;
uniform sampler2D uTexture;

out vec4 fragColor;

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  vec2 center = vec2(0.5, 0.78);
  vec2 delta = uv - center;
  float dist = length(delta * vec2(uSize.x / max(uSize.y, 1.0), 1.0));
  float radius = mix(0.04, 1.15, clamp(uProgress, 0.0, 1.0));
  float band = exp(-pow((dist - radius) * 9.0, 2.0));
  vec2 dir = dist > 0.0001 ? normalize(delta) : vec2(0.0, -1.0);
  float bend = band * uStrength * 0.045 * (1.0 - uProgress * 0.35);
  vec2 sampleUv = clamp(uv + dir * bend, vec2(0.0), vec2(1.0));
#ifdef IMPELLER_TARGET_OPENGLES
  sampleUv.y = 1.0 - sampleUv.y;
#endif
  vec4 color = texture(uTexture, sampleUv);
  float bloom = band * (0.42 + 0.28 * (1.0 - uProgress));
  color.rgb = mix(color.rgb, vec3(1.0), bloom);
  fragColor = color;
}
