idf_component_register(SRCS "main.c" "network.c" "web.c" "ota.c"
    PRIV_REQUIRES app_update esp_http_server esp_wifi esp_netif esp_event nvs_flash
                  esp_timer mbedtls espressif__cjson espressif__mdns)

file(GLOB_RECURSE web_files CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/web/*")
set(asset_header "${CMAKE_CURRENT_BINARY_DIR}/web_assets.h")
add_custom_command(OUTPUT "${asset_header}"
    COMMAND "${PYTHON}" "${CMAKE_CURRENT_SOURCE_DIR}/pack_web.py"
            "${CMAKE_CURRENT_SOURCE_DIR}/web" "${asset_header}"
    DEPENDS ${web_files} "${CMAKE_CURRENT_SOURCE_DIR}/pack_web.py" VERBATIM)
target_sources(${COMPONENT_LIB} PRIVATE "${asset_header}")
target_include_directories(${COMPONENT_LIB} PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
