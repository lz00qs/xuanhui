idf_build_get_property(HUB_SW2_SAMPLE HUB_SW2_SAMPLE)
if(HUB_SW2_SAMPLE)
    set(hap_deps esp_hap_core esp_hap_apple_profiles esp_hap_platform)
endif()

idf_component_register(SRCS "main.c" "board.c" "network.c" "web.c" "ota.c"
                            "ch224q.c" "pd_policy.c" "pd.c" "sw2.c" "light_api.c"
                            "settings_policy.c" "settings_store.c" "settings.c"
                            "power_policy.c" "power_control.c" "power_selftest.c" "power.c" "light.c"
    PRIV_REQUIRES app_update esp_http_server esp_wifi esp_netif esp_event nvs_flash
                  esp_driver_gpio esp_driver_ledc esp_driver_i2c esp_timer mbedtls
                  espressif__cjson espressif__mdns ${hap_deps})

if(HUB_LOAD_BENCH)
    target_sources(${COMPONENT_LIB} PRIVATE "bench.c")
    target_compile_definitions(${COMPONENT_LIB} PRIVATE HUB_LOAD_BENCH=1)
elseif(HUB_SW2_SAMPLE)
    target_sources(${COMPONENT_LIB} PRIVATE "sw2_sample.c" "pdm_ledc.c"
                   "homekit_policy.c" "homekit_store.c" "homekit.c")
    target_compile_definitions(${COMPONENT_LIB} PRIVATE HUB_SW2_SAMPLE=1)
endif()

file(GLOB_RECURSE web_files CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/web/*")
set(asset_header "${CMAKE_CURRENT_BINARY_DIR}/web_assets.h")
add_custom_command(OUTPUT "${asset_header}"
    COMMAND "${PYTHON}" "${CMAKE_CURRENT_SOURCE_DIR}/pack_web.py"
            "${CMAKE_CURRENT_SOURCE_DIR}/web" "${asset_header}"
    DEPENDS ${web_files} "${CMAKE_CURRENT_SOURCE_DIR}/pack_web.py" VERBATIM)
target_sources(${COMPONENT_LIB} PRIVATE "${asset_header}")
target_include_directories(${COMPONENT_LIB} PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
