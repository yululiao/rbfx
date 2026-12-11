// Ground overlays and a 4x4 shoreline foam atlas; no scene-depth dependency.
#define UNLIT
#define URHO3D_PIXEL_NEED_TEXCOORD
#define URHO3D_PIXEL_NEED_WORLD_POSITION
#include "_Material.glsl"
#include "_DefaultSamplers.glsl"
#ifdef URHO3D_VERTEX_SHADER
void main()
{
    VertexTransform vertexTransform = GetVertexTransform();
    Vertex_SetAll(vertexTransform, cNormalScale, cUOffset, cVOffset, cLMOffset);
}
#endif
#ifdef URHO3D_PIXEL_SHADER
#ifdef FOAM_ATLAS
vec4 SampleFoam(float frame, vec2 uv)
{
    vec2 cell = vec2(mod(frame, 4.0), floor(frame / 4.0));
    // Half-texel inset prevents sampling adjacent frames in the 1254px atlas.
    vec2 atlasUV = (cell + clamp(uv, vec2(2.0 / 1254.0), vec2(1.0 - 2.0 / 1254.0))) * 0.25;
    vec4 texel = texture2D(sAlbedo, atlasUV);
    texel.rgb = GammaToLightSpace(texel.rgb) * texel.a;
    return texel;
}
#endif
void main()
{
    float d = clamp(vTexCoord.x, -1.0, 1.0);
    vec2 p = vWorldPos.xz;
    float variation = 0.5 + 0.5 * sin(p.x * 1.7 + sin(p.y * 1.3));
    vec3 color = cMatDiffColor.rgb;
    float alpha;
#ifdef FOAM_ATLAS
    // Match the reviewed 120ms/frame preview; offset neighboring six-meter tiles.
    float frame = mod(cElapsedTime.y / 0.12 + floor(vTexCoord.x) * 3.0, 16.0);
    vec2 uv = vec2(fract(vTexCoord.x), vTexCoord.y);
    vec4 foam = mix(SampleFoam(floor(frame), uv), SampleFoam(mod(floor(frame) + 1.0, 16.0), uv), fract(frame));
    color *= foam.rgb / max(foam.a, 0.001);
    alpha = foam.a * cMatDiffColor.a;
    // Fade the tile margins and first/last frames for a soft, gap-free restart.
    alpha *= smoothstep(0.0, 0.08, uv.x) * (1.0 - smoothstep(0.92, 1.0, uv.x));
    alpha *= smoothstep(0.0, 1.0, frame) * (1.0 - smoothstep(14.0, 16.0, frame));
#elif defined(WET_SAND)
    // Fade into dry sand; the underlying sand still supplies lighting/shadows.
    alpha = cMatDiffColor.a * (1.0-smoothstep(0.05, 1.0, d));
    alpha *= smoothstep(0.0, 0.6, d) * (0.86 + 0.14 * variation);
#else
    float waterAlpha = cMatDiffColor.a * smoothstep(-1.0, -0.1, d) * (1.0-smoothstep(0.02, 1.0, d));
    alpha = waterAlpha;
#endif
    // Engine output conversion keeps this consistent with the active color space.
    SurfaceData surfaceData;
    Surface_SetCommon(surfaceData);
    gl_FragColor = GetFragmentColorAlpha(color, alpha, surfaceData.fogFactor);
}
#endif
