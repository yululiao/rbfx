cmake_minimum_required(VERSION 3.20)
project(WechatGLXTest LANGUAGES CXX)
include(../../Source/MinigamePlayer/WeChatGLX.cmake)
add_executable(probe probe.cpp)
target_link_options(probe PRIVATE -sMIN_WEBGL_VERSION=2 -sMAX_WEBGL_VERSION=2
    -sFULL_ES3=1 -sGL_ENABLE_GET_PROC_ADDRESS=1 -sMODULARIZE=1 -sALLOW_MEMORY_GROWTH=1
    -sDYNAMIC_EXECUTION=0 -sENVIRONMENT=node -sASSERTIONS=0)
rbfx_link_wechat_glx(probe)
