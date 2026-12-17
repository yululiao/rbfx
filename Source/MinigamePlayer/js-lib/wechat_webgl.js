// Emscripten's WebGL glue rebuilds its element-array-buffer shadow from
// getParameter(ELEMENT_ARRAY_BUFFER_BINDING) whenever a VAO is bound. Vendor WebGL
// implementations (WeChat) answer that query with null, so the shadow drops to 0 and
// glDrawElements takes the client-memory index path, reading indices from the wrong place.
// Track the element buffer binding per VAO in JS instead.
addToLibrary({
  $rbfxVaoState: { cur: 0, elem: { 0: 0 } },

  emscripten_glBindBuffer__deps: ['$rbfxVaoState', '$GL'],
  emscripten_glBindBuffer: (target, buffer) => {
    if (buffer && !GL.buffers[buffer]) {
      var b = GLctx.createBuffer();
      b.name = buffer;
      GL.buffers[buffer] = b;
    }
    if (target == 0x8892 /*GL_ARRAY_BUFFER*/) {
      GLctx.currentArrayBufferBinding = buffer;
    } else if (target == 0x8893 /*GL_ELEMENT_ARRAY_BUFFER*/) {
      GLctx.currentElementArrayBufferBinding = buffer;
      rbfxVaoState.elem[rbfxVaoState.cur || 0] = buffer;
    } else if (target == 0x88EB /*GL_PIXEL_PACK_BUFFER*/) {
      GLctx.currentPixelPackBufferBinding = buffer;
    } else if (target == 0x88EC /*GL_PIXEL_UNPACK_BUFFER*/) {
      GLctx.currentPixelUnpackBufferBinding = buffer;
    }
    GLctx.bindBuffer(target, GL.buffers[buffer]);
  },

  emscripten_glBindVertexArray__deps: ['$rbfxVaoState', '$GL'],
  emscripten_glBindVertexArray: (vao) => {
    GLctx.bindVertexArray(GL.vaos[vao]);
    rbfxVaoState.cur = vao | 0;
    var elem = rbfxVaoState.elem[vao | 0] || 0;
    if (elem && !GL.buffers[elem])
      elem = 0;
    GLctx.currentElementArrayBufferBinding = elem;
    // Vendor contexts may not restore the element buffer along with the VAO.
    if (elem)
      GLctx.bindBuffer(0x8893 /*GL_ELEMENT_ARRAY_BUFFER*/, GL.buffers[elem]);
  },
});
