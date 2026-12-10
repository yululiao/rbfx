#define URHO3D_PIXEL_NEED_TEXCOORD
#define URHO3D_PIXEL_NEED_WORLD_POSITION
#define URHO3D_CUSTOM_MATERIAL_UNIFORMS

#define URHO3D_MATERIAL_ALBEDO URHO3D_TEXTURE_ALBEDO
#define URHO3D_MATERIAL_NORMAL URHO3D_TEXTURE_NORMAL
#define URHO3D_MATERIAL_PROPERTIES URHO3D_TEXTURE_PROPERTIES
#define URHO3D_MATERIAL_EMISSION URHO3D_TEXTURE_EMISSION

#include "_Config.glsl"
#include "_Uniforms.glsl"
UNIFORM_BUFFER_BEGIN(4, Material)
    DEFAULT_MATERIAL_UNIFORMS
    UNIFORM(vec4 cShoreFade)
    UNIFORM(vec4 cShoreMask)
UNIFORM_BUFFER_END(4, Material)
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
void main()
{
    vec2 shoreUV = (vWorldPos.xz-cShoreMask.xy)*cShoreMask.zw;
    float distanceToShore = texture2D(sAlbedo, shoreUV).r * 4.0;
    float shoreAlpha = min(smoothstep(cShoreFade.x, cShoreFade.y, vWorldPos.y), smoothstep(0.0, 2.5, distanceToShore));
#ifdef SHORE_EDGE
    // Only the transition strip is transparent; the island interior stays opaque.
    if (shoreAlpha >= .999 || shoreAlpha <= .001) discard;
#else
    if (shoreAlpha < .999) discard;
#endif
#ifdef URHO3D_DEPTH_ONLY_PASS
    Pixel_DepthOnly(sAlbedo, vTexCoord);
#else
    SurfaceData surfaceData;

    Surface_SetCommon(surfaceData);
    Surface_SetAmbient(surfaceData, sEmission, vTexCoord2);
    Surface_SetNormal(surfaceData, vNormal, sNormal, vTexCoord, vTangent, vBitangentXY);
    Surface_SetPhysicalProperties(surfaceData, cRoughness, cMetallic, cDielectricReflectance, sProperties, vTexCoord);
    Surface_SetLegacyProperties(surfaceData, cMatSpecColor.a, sEmission, vTexCoord);
    Surface_SetCubeReflection(surfaceData, sReflection0, sReflection1, vReflectionVec, vWorldPos);
    Surface_SetPlanarReflection(surfaceData, sReflection0, cReflectionPlaneX, cReflectionPlaneY);
    Surface_SetBackground(surfaceData, sEmission, sDepthBuffer);
    Surface_SetBaseAlbedo(surfaceData, cMatDiffColor, cAlphaCutoff, vColor, sAlbedo, vTexCoord, URHO3D_MATERIAL_ALBEDO);
#ifdef SHORE_EDGE
    surfaceData.albedo.a *= shoreAlpha;
    surfaceData.albedo.rgb *= mix(vec3(.72,.76,.78), vec3(1.0), shoreAlpha);
#endif
    Surface_SetBaseSpecular(surfaceData, cMatSpecColor, cMatEnvMapColor, sProperties, vTexCoord);
    Surface_SetAlbedoSpecular(surfaceData);
    Surface_SetEmission(surfaceData, cMatEmissiveColor, sEmission, vTexCoord, URHO3D_MATERIAL_EMISSION);
    Surface_ApplySoftFadeOut(surfaceData, vWorldDepth, cFadeOffsetScale);

    half3 surfaceColor = GetSurfaceColor(surfaceData);
    gl_FragColor = GetFragmentColorAlpha(surfaceColor, surfaceData.albedo.a, surfaceData.fogFactor);
#endif
}
#endif
