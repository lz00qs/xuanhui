cmake_minimum_required(VERSION 3.22)

option(XH_LOAD_BENCH "One-shot tests on the 8S LED fixture" OFF)
option(XH_8S_SAMPLE "Wheel and web control on the original 8S prototype" OFF)
option(XH_MULTI_DEVICE "Append the last two STA MAC bytes to discovery names" OFF)
if(XH_8S_SAMPLE)
    if(XH_LOAD_BENCH OR NOT CMAKE_BINARY_DIR MATCHES "/build-8s$")
        message(FATAL_ERROR "Use build-8s without XH_LOAD_BENCH for the 8S prototype")
    endif()
    set(PROJECT_VER "8s-1.17")
    include(homekit/sdk.cmake)
endif()
if(XH_LOAD_BENCH)
    if(NOT CMAKE_BINARY_DIR MATCHES "/build-load$")
        message(FATAL_ERROR "Use the dedicated build-load directory for XH_LOAD_BENCH")
    endif()
    set(PROJECT_VER "load-bench-7")
endif()

include($ENV{IDF_PATH}/tools/cmake/project.cmake)
idf_build_set_property(MINIMAL_BUILD ON)
idf_build_set_property(XH_8S_SAMPLE "${XH_8S_SAMPLE}")
if(XH_8S_SAMPLE)
    idf_build_set_property(DEPENDENCIES_LOCK "dependencies.8s.lock")
endif()
project(xuanhui-hub)

# Keep ESP-IDF's flash inputs intact. Name the OTA copy from the actual app descriptor.
add_custom_target(xh-ota ALL
    COMMAND "${PYTHON}" "${CMAKE_CURRENT_SOURCE_DIR}/ota.py" --package
            "${CMAKE_BINARY_DIR}/${PROJECT_NAME}.bin"
    DEPENDS app VERBATIM)
