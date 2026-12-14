// Run with node test.js <absolute path to the built probe.js>.
const assert = require('node:assert/strict');
const create = require(process.argv[2]);
async function run(mode) {
    const calls = [];
    let flush;
    const api = {
        isWebGL2: true, platform: 1, ctxid: 7,
        registerAfterDoFrame(fn) { flush = fn; },
        batchRender() { return 0; },
        batchRenderAsync(view) {
            assert.ok(view instanceof Uint32Array && view.length > 0);
            calls.push('batch');
        }
    };
    const gl = {
        clearColor() { calls.push('color'); },
        clear() { calls.push('clear'); },
        drawArrays() { calls.push('draw'); },
        createBuffer() { return {}; },
        bindBuffer() {},
        bufferData() { calls.push('upload'); },
        drawElements(mode, count, type, offset) {
            assert.deepEqual([mode, count, type, offset], [4, 3, 5123, 0]);
            calls.push('indexed');
        },
        deleteBuffer() {},
        getParameter() { return 8; },
        getSupportedExtensions() { return []; },
        getExtension() { return null; }
    };
    const canvas = {getContext(kind) {
        if (kind === 'wxwebgl2') {
            assert.ok(['supported', 'missing', 'throws'].includes(mode));
            if (mode === 'throws') throw new Error('unsupported context');
            return mode === 'missing' ? null : {...gl, canvas, emscriptenGLX: api};
        }
        assert.equal(kind, 'webgl2');
        return gl;
    }};
    gl.canvas = canvas;
    global.document = {querySelector: () => canvas, getElementById: () => canvas};
    global.window = global;
    global.WebGLRenderingContext = class {};
    global.wx = {env: {isSupportEmscriptenGLX: mode !== 'unsupported'}};
    global.rbfx = {env: {is_wechat: mode !== 'douyin', is_devtools: mode === 'devtools'},
        game_config: {enable_emscripten_glx: mode !== 'disabled'}};
    await create({canvas});
    if (mode === 'supported') {
        assert.equal(typeof flush, 'function');
        flush();
        assert.deepEqual(calls, ['batch']);
    } else {
        assert.deepEqual(calls, ['color', 'clear', 'draw', 'upload', 'indexed']);
    }
    console.log('PASS', mode);
}
(async () => {
    for (const mode of ['unsupported', 'disabled', 'devtools', 'douyin', 'missing', 'throws', 'supported'])
        await run(mode);
})().catch(error => { console.error(error); process.exitCode = 1; });
