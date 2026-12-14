// Only linked into the WeChat GLX variant. The loading screen already uses the
// ordinary WebGL2 canvas. Acquire its vendor interface when SDL attaches.
Module['preRun'] = [].concat(Module['preRun'] || [], function () {
    const host = globalThis.rbfx;
    const wxApi = globalThis.wx;
    const eligible = host && host.env.is_wechat && !host.env.is_devtools &&
        wxApi && wxApi.env && wxApi.env.isSupportEmscriptenGLX &&
        (!host.game_config || host.game_config.enable_emscripten_glx !== false);
    const create = GL.createContext;
    const makeCurrent = GL.makeContextCurrent;
    let active = null;
    let initialized = false;

    GL.createContext = function (canvas, attrs) {
        let ctx;
        if (eligible && canvas === Module['canvas'] && attrs.majorVersion === 2) {
            try {
                ctx = canvas.getContext('wxwebgl2', attrs);
            } catch (error) {
                console.warn('[rbfx] wxwebgl2 unavailable', error);
            }
        }
        const api = ctx && ctx.emscriptenGLX;
        if (!api || !api.isWebGL2 || typeof api.batchRender !== 'function' ||
            typeof api.batchRenderAsync !== 'function' || typeof api.registerAfterDoFrame !== 'function' ||
            api.ctxid == null) {
            if (!initialized) {
                Module['_glxInit'](0);
                console.info('[rbfx] renderer: WebGL2 (GLX fallback)');
                initialized = true;
            }
            return create.call(GL, canvas, attrs);
        }
        if (!active) {
            Module['wxContextGlobal'] = api;
            Module['_glxInit'](1);
            Module['_glxInitBufferDataAndGlState'](2, api.platform);
            initialized = true;
            console.info('[rbfx] renderer: WeChat EmscriptenGLX');
        }
        active = ctx;
        return GL.registerContext(ctx, attrs);
    };
    GL.makeContextCurrent = function (handle) {
        const ok = makeCurrent.call(GL, handle);
        if (ok && handle && active && GL.currentContext.GLctx === active)
            Module['_glxUpdateContextId'](active.emscriptenGLX.ctxid);
        return ok;
    };
});
