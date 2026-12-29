#version 460 core
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform vec2 uProofSize;
uniform float uEv;
uniform float uHdr;
uniform float uTone;
uniform vec4 uTonal; // contrast, highlights, shadows, whites
uniform float uBlacks;
uniform sampler2D uTexture;

out vec4 fragColor;

// Two adjacent opaque RGB8 texels hold signed log16. Sampling at texel
// centers avoids mixing encoded values before decoding.
vec3 decodePair(vec3 high, vec3 low) {
  vec3 code = floor(high * 255.0 + 0.5) * 256.0 + floor(low * 255.0 + 0.5);
  vec3 negative = step(vec3(32768.0), code);
  vec3 magnitude = code - negative * 32768.0;
  return (1.0 - 2.0 * negative) * exp2((magnitude - 1.0) * (64.0 / 32766.0) - 32.0)
      * step(vec3(0.5), magnitude);
}
float hable(float v) {
  return ((v * (0.15 * v + 0.05) + 0.004) / (v * (0.15 * v + 0.5) + 0.06)) - 0.02 / 0.3;
}
float tone(float x) {
  if (uHdr < 0.5) return x;
  if (uTone > 3.5) return x * (2.51*x + 0.03) / (x * (2.43*x + 0.59) + 0.14);
  if (uTone > 2.5) return hable(x) / hable(11.2);
  return x / (1.0 + x);
}
float gamutWeight(float x, float y) {
  if (x > 1.0) return (1.0-y)/max(x-y, 1e-12);
  if (x < 0.0) return y/max(y-x, 1e-12);
  return 1.0;
}
vec3 srgb(vec3 linear) {
  vec3 v=clamp(linear,0.0,1.0);
  return mix(12.92*v, 1.055*pow(v,vec3(1.0/2.4))-0.055, step(vec3(0.0031308),v));
}
void main() {
  vec2 pos = floor(clamp(FlutterFragCoord().xy / uSize, vec2(0.0), vec2(0.999999)) * uProofSize);
  vec2 packedSize = vec2(uProofSize.x*2.0, uProofSize.y);
  vec4 hi = texture(uTexture, (vec2(pos.x*2.0,pos.y)+vec2(0.5))/packedSize);
  vec4 lo = texture(uTexture, (vec2(pos.x*2.0+1.0,pos.y)+vec2(0.5))/packedSize);
  if (hi.a < 0.5) { fragColor=vec4(0.0,0.0,0.0,1.0); return; }
  vec3 rgb=decodePair(hi.rgb,lo.rgb)*exp2(uEv);
  float y=max(0.0,dot(rgb,vec3(0.2126,0.7152,0.0722)));
  float t=y/(y+0.18);
  float gain=exp2(uTonal.x*(2.0*t-1.0)+uTonal.y*t*t+uTonal.z*(1.0-t)*(1.0-t)+uTonal.w*t+uBlacks*(1.0-t));
  float outputY=tone(y*gain);
  rgb=y>1e-12?rgb*(outputY/y):vec3(0.0);
  float neutral=clamp(outputY,0.0,1.0);
  float weight=min(gamutWeight(rgb.r,neutral),min(gamutWeight(rgb.g,neutral),gamutWeight(rgb.b,neutral)));
  fragColor=vec4(srgb(vec3(neutral)+weight*(rgb-vec3(neutral))),1.0);
}
