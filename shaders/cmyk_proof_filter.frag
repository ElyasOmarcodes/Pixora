#version 460 core

// Print soft proof as an image filter (ImageFilter.shader): the same
// lookup as cmyk_proof.frag, applied by the GPU to what the canvas draws.
//
// Print soft proof: each pixel of [uImg] through a 3D table [uLut] (the
// colour after sRGB → CMYK → sRGB through a print profile), interpolated
// trilinearly between its N³ grid points. The table is an N² × N image:
// x = r + N·g, y = b (grid indices). Works on straight colour.

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uN;
uniform sampler2D uImg;
uniform sampler2D uLut;

out vec4 fragColor;

vec3 at(float r, float g, float b) {
  return texture(uLut, vec2((r + uN * g + 0.5) / (uN * uN), (b + 0.5) / uN)).rgb;
}

void main() {
  vec2 p = FlutterFragCoord().xy / uSize;
#ifdef IMPELLER_TARGET_OPENGLES
  p.y = 1.0 - p.y;
#endif
  vec4 c = texture(uImg, p);
  if (c.a <= 0.0) {
    fragColor = vec4(0.0);
    return;
  }
  vec3 s = clamp(c.rgb / c.a, 0.0, 1.0) * (uN - 1.0);
  vec3 i0 = floor(s);
  vec3 i1 = min(i0 + 1.0, vec3(uN - 1.0));
  vec3 f = s - i0;
  vec3 c00 = mix(at(i0.r, i0.g, i0.b), at(i1.r, i0.g, i0.b), f.r);
  vec3 c10 = mix(at(i0.r, i1.g, i0.b), at(i1.r, i1.g, i0.b), f.r);
  vec3 c01 = mix(at(i0.r, i0.g, i1.b), at(i1.r, i0.g, i1.b), f.r);
  vec3 c11 = mix(at(i0.r, i1.g, i1.b), at(i1.r, i1.g, i1.b), f.r);
  vec3 v = mix(mix(c00, c10, f.g), mix(c01, c11, f.g), f.b);
  fragColor = vec4(v * c.a, c.a);
}
