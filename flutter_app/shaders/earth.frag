#version 460 core
#include <flutter/runtime_effect.glsl>

// Orthographic raycast 3D Earth sphere shader for Maprisma Radio.
// Shares exact inverse rotation maths with GlobeCamera.unproject().
// Outputs premultiplied alpha so Maprisma's Glassy/Transparent windows shine behind the globe.

uniform vec2 uCenter;
uniform float uRadius;
uniform float uCenterLat;
uniform float uCenterLon;
uniform float uIsDark;
uniform vec3 uAccent;
uniform float uPixelScale;
uniform vec3 uSunDir;
uniform float uDayNight;

uniform sampler2D uTex;

out vec4 fragColor;

const float PI = 3.14159265359;
const float TWO_PI = 6.28318530718;
const float HALF_PI = 1.57079632679;

void main() {
  vec2 pos = FlutterFragCoord().xy;
  vec2 p = vec2((pos.x - uCenter.x) / uRadius, -(pos.y - uCenter.y) / uRadius);
  float r2 = dot(p, p);
  float r = sqrt(r2);

  // Outer atmospheric halo around the planet limb (premultiplied alpha).
  if (r > 1.0) {
    float dist = r - 1.0;
    float haloMax = 0.14;
    if (dist > haloMax) {
      fragColor = vec4(0.0);
      return;
    }
    float falloff = exp(-dist * 24.0) * (1.0 - smoothstep(0.0, haloMax, dist));
    vec3 glowCol = mix(vec3(0.22, 0.62, 0.96), uAccent, 0.45);
    float glowAlpha = falloff * (uIsDark > 0.5 ? 0.52 : 0.34);
    fragColor = vec4(glowCol * glowAlpha, glowAlpha);
    return;
  }

  // Anti-aliased edge mask (edge0 < edge1 strictly for portable GLSL).
  float aa = max(uPixelScale * 1.4, 0.0025);
  float edgeAlpha = 1.0 - smoothstep(1.0 - aa, 1.0, r);

  float z2 = sqrt(max(0.0, 1.0 - r2));

  // Exact inverse of GlobeCamera.project()
  float cLat = cos(uCenterLat);
  float sLat = sin(uCenterLat);
  float cLon = cos(uCenterLon);
  float sLon = sin(uCenterLon);

  float x1 = p.x;
  float y1 = p.y * cLat + z2 * sLat;
  float z1 = -p.y * sLat + z2 * cLat;

  float wx = x1 * cLon + z1 * sLon;
  float wy = y1;
  float wz = -x1 * sLon + z1 * cLon;

  float lat = asin(clamp(wy, -1.0, 1.0));
  float lon = atan(wx, wz);

  vec2 uv = vec2(
    fract((lon + PI) / TWO_PI),
    clamp((HALF_PI - lat) / PI, 0.001, 0.999)
  );

  vec3 baseCol = texture(uTex, uv).rgb;

  // Tactile 3D spherical lighting in camera space.
  vec3 normal = vec3(p.x, p.y, z2);
  vec3 lightDir = normalize(vec3(-0.42, 0.44, 0.79));
  float ndotl = max(dot(normal, lightDir), 0.0);

  float shade = uIsDark > 0.5
      ? (0.58 + 0.52 * ndotl)
      : (0.76 + 0.28 * ndotl);

  vec3 halfVec = normalize(lightDir + vec3(0.0, 0.0, 1.0));
  float spec = pow(max(dot(normal, halfVec), 0.0), 28.0) * (uIsDark > 0.5 ? 0.14 : 0.10);

  float fresnel = pow(1.0 - z2, 2.8);
  vec3 rimColor = mix(
    uIsDark > 0.5 ? vec3(0.26, 0.68, 1.0) : vec3(0.42, 0.72, 0.98),
    uAccent,
    0.35
  );

  vec3 lit = baseCol * shade + vec3(spec);
  if (uDayNight > 0.5) {
    float sunDot = dot(vec3(wx, wy, wz), normalize(uSunDir));
    float nightFloor = uIsDark > 0.5 ? 0.36 : 0.48;
    float daySmooth = smoothstep(-0.14, 0.14, sunDot);
    float solarFactor = mix(nightFloor, 1.08, daySmooth);
    float twilight = exp(-(sunDot * 6.5) * (sunDot * 6.5)) * (uIsDark > 0.5 ? 0.14 : 0.09);
    vec3 twilightCol = vec3(0.96, 0.55, 0.28);
    lit = baseCol * shade * solarFactor + vec3(spec * (0.35 + 0.65 * daySmooth)) + twilightCol * twilight;
  }
  lit = mix(lit, rimColor, fresnel * (uIsDark > 0.5 ? 0.55 : 0.36));

  float limb = smoothstep(0.96, 1.0, r) * 0.18;
  lit = mix(lit, rimColor, limb);

  vec3 glowCol = mix(vec3(0.22, 0.62, 0.96), uAccent, 0.45);
  float outerAlpha = (1.0 - edgeAlpha) * (uIsDark > 0.5 ? 0.45 : 0.30);
  float finalAlpha = clamp(edgeAlpha + outerAlpha, 0.0, 1.0);
  vec3 premul = lit * edgeAlpha + glowCol * outerAlpha;
  fragColor = vec4(premul, finalAlpha);
}
