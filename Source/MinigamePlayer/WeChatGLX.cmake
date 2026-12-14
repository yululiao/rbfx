# WeChat distributes a precompiled archive. Keep it out of source control and
# verify both the download and user-provided offline copies before linking.
function(rbfx_link_wechat_glx target)
    set(WECHAT_GLX_ARCHIVE "${CMAKE_BINARY_DIR}/wechat-glx-0.1.12.zip" CACHE FILEPATH
        "Official WeChat EmscriptenGLX 0.1.12 zip (downloaded if missing)")
    set(hash 67eab09a17aa9005d515aef31b73d7fbed198bd574d9038ddae4ac511a37c619)
    if (NOT EXISTS "${WECHAT_GLX_ARCHIVE}")
        file(DOWNLOAD
            "https://game.weixin.qq.com/cgi-bin/gamewxagwasmsplitwap/getunityplugininfo?download=1&biz_id=1&version=0.1.12"
            "${WECHAT_GLX_ARCHIVE}" TLS_VERIFY ON EXPECTED_HASH SHA256=${hash} TIMEOUT 60)
    endif ()
    file(SHA256 "${WECHAT_GLX_ARCHIVE}" actual)
    if (NOT actual STREQUAL hash)
        message(FATAL_ERROR "Unexpected WeChat GLX archive checksum: ${WECHAT_GLX_ARCHIVE}")
    endif ()
    set(dir "${CMAKE_CURRENT_BINARY_DIR}/wechat-glx")
    set(lib "${dir}/libemscriptenglx_3.1.51.a")
    file(ARCHIVE_EXTRACT INPUT "${WECHAT_GLX_ARCHIVE}" DESTINATION "${dir}"
        PATTERNS libemscriptenglx_3.1.51.a)
    # Pull in GLX before Emscripten's system GL library, even with dead stripping.
    target_link_libraries(${target} PRIVATE "${lib}")
    set(hook "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/pre-js/wechat_glx.js")
    target_link_options(${target} PRIVATE
        "-Wl,-u,glxInit" "-Wl,-u,glxInitBufferDataAndGlState" "-Wl,-u,glxUpdateContextId"
        "-Wl,-u,glxCommandBufferFlush"
        "-sEXPORTED_FUNCTIONS=_main,_malloc,_free,_glxInit,_glxInitBufferDataAndGlState,_glxUpdateContextId,_glxCommandBufferFlush"
        "-sEXPORTED_RUNTIME_METHODS=HEAP8,HEAPU8,HEAP16,HEAPU16,HEAP32,HEAPU32,HEAPF32,lengthBytesUTF8,stringToUTF8"
        "--pre-js=${hook}")
    set_property(TARGET ${target} APPEND PROPERTY LINK_DEPENDS "${hook}")
endfunction()
