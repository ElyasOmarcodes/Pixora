#version 460 core

// Photoshop adjustments on [uImg] (premultiplied), on straight colour,
// alpha kept. uMode 0: each channel through its own 256-entry table;
// 1: luminance (0.3 R + 0.59 G + 0.11 B) through one table to a colour;
// 2: a uN³ colour cube, trilinear. [uTab] holds the table: 256 x 1 for 0
// and 1; (uN·uN) x uN for the cube (red along x within a blue slice,
// slices side by side, green along y).

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uMode;
uniform float uN;
uniform sampler2D uImg;
uniform sampler2D uTab;

out vec4 fragColor;

vec4 lut(float v) {
  return texture(uTab, vec2((floor(clamp(v, 0.0, 1.0) * 255.0 + 0.5) + 0.5) / 256.0, 0.5));
}

vec3 cell(float r, float g, float b) {
  float n = uN;
  return texture(uTab, vec2((b * n + r + 0.5) / (n * n), (g + 0.5) / n)).rgb;
}

vec3 cube(vec3 c) {
  float n1 = uN - 1.0;
  vec3 f = clamp(c, 0.0, 1.0) * n1;
  vec3 i0 = floor(f);
  vec3 i1 = min(i0 + 1.0, vec3(n1));
  vec3 t = f - i0;
  vec3 c00 = mix(cell(i0.r, i0.g, i0.b), cell(i1.r, i0.g, i0.b), t.r);
  vec3 c10 = mix(cell(i0.r, i1.g, i0.b), cell(i1.r, i1.g, i0.b), t.r);
  vec3 c01 = mix(cell(i0.r, i0.g, i1.b), cell(i1.r, i0.g, i1.b), t.r);
  vec3 c11 = mix(cell(i0.r, i1.g, i1.b), cell(i1.r, i1.g, i1.b), t.r);
  return mix(mix(c00, c10, t.g), mix(c01, c11, t.g), t.b);
}

void main() {
  vec2 p = FlutterFragCoord().xy / uSize;
  vec4 c = texture(uImg, p);
  if (c.a <= 0.0) {
    fragColor = vec4(0.0);
    return;
  }
  vec3 u = c.rgb / c.a;
  vec3 o;
  if (uMode < 0.5) {
    o = vec3(lut(u.r).r, lut(u.g).g, lut(u.b).b);
  } else if (uMode < 1.5) {
    o = lut(dot(u, vec3(0.3, 0.59, 0.11))).rgb;
  } else {
    o = cube(u);
  }
  fragColor = vec4(o * c.a, c.a);
}
