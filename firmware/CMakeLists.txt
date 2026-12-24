cmake_minimum_required(VERSION 3.22)

option(XH_LOAD_BENCH "One-shot tests on the 8S LED fixture" OFF)
if(XH_LOAD_BENCH)
    if(NOT CMAKE_BINARY_DIR MATCHES "/build-load$")
        message(FATAL_ERROR "Use the dedicated build-load directory for XH_LOAD_BENCH")
    endif()
    set(PROJECT_VER "load-bench-7")
else()
    set(version_file "${CMAKE_CURRENT_SOURCE_DIR}/../VERSION")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${version_file}")
    file(READ "${version_file}" PROJECT_VER)
    string(STRIP "${PROJECT_VER}" PROJECT_VER)
    if(NOT PROJECT_VER MATCHES "^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)$")
        message(FATAL_ERROR "VERSION must contain an X.Y.Z release version")
    endif()
    include(homekit/sdk.cmake)
endif()

include($ENV{IDF_PATH}/tools/cmake/project.cmake)
idf_build_set_property(MINIMAL_BUILD ON)
idf_build_set_property(XH_LOAD_BENCH "${XH_LOAD_BENCH}")
if(XH_LOAD_BENCH)
    idf_build_set_property(DEPENDENCIES_LOCK "dependencies.load.lock")
endif()
project(xuanhui-hub)

# Keep ESP-IDF's flash inputs intact. Name the OTA copy from the actual app descriptor.
add_custom_target(xh-ota ALL
    COMMAND "${PYTHON}" "${CMAKE_CURRENT_SOURCE_DIR}/ota.py" --package
            "${CMAKE_BINARY_DIR}/${PROJECT_NAME}.bin"
    DEPENDS app VERBATIM)
