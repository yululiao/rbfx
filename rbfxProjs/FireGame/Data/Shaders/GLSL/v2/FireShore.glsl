// Narrow shoreline overlays; no scene-depth or extra texture dependency.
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
void main()
{
    float d = clamp(vTexCoord.x, -1.0, 1.0);
    vec2 p = vWorldPos.xz;
    float variation = 0.5 + 0.5 * sin(p.x * 1.7 + sin(p.y * 1.3));
    vec3 color = cMatDiffColor.rgb;
    float alpha;
#ifdef WET_SAND
    // Fade into dry sand; the underlying sand still supplies lighting/shadows.
    alpha = cMatDiffColor.a * (1.0-smoothstep(0.05, 1.0, d));
    alpha *= smoothstep(0.0, 0.6, d) * (0.86 + 0.14 * variation);
#else
    float time = cElapsedTime.y;
    float waterAlpha = cMatDiffColor.a * smoothstep(-1.0, -0.1, d) * (1.0-smoothstep(0.02, 1.0, d));
    float wave = 0.5 + 0.5*sin(time*1.25 + p.x*.12 + p.y*.09);
    float line = .035 + .14*wave + .012*sin(p.x*2.1+p.y*1.6);
    float foam = 1.0-smoothstep(.018, .065, abs(d-line));
    float gaps = smoothstep(-.25,.45, sin(p.x*1.15+p.y*.83+sin(p.x*.39-p.y*.51)));
    foam *= gaps * (.24+.32*wave) * (.75+.25*variation);
    alpha = waterAlpha + foam*(1.0-waterAlpha);
    color = (color*waterAlpha*(1.0-foam) + vec3(.79,.89,.82)*foam)/max(alpha,.001);
#endif
    // Engine output conversion keeps this consistent with the active color space.
    SurfaceData surfaceData;
    Surface_SetCommon(surfaceData);
    gl_FragColor = GetFragmentColorAlpha(color, alpha, surfaceData.fogFactor);
}
#endif
