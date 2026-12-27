idf_build_get_property(XH_DEV_BOARD XH_DEV_BOARD)
idf_build_get_property(XH_APP_TEST XH_APP_TEST)
idf_build_get_property(XH_LOAD_BENCH XH_LOAD_BENCH)
idf_build_get_property(XH_BLE_LAB XH_BLE_LAB)
idf_build_get_property(XH_SCAN_DIAG XH_SCAN_DIAG)
idf_build_get_property(XH_SCAN_AB XH_SCAN_AB)
idf_build_get_property(XH_SCAN_USB XH_SCAN_USB)
if(NOT XH_LOAD_BENCH)
    set(full_deps esp_hap_core esp_hap_apple_profiles esp_hap_platform bt espressif__libsodium)
endif()
if(XH_SCAN_USB)
    set(scan_usb_dep esp_driver_usb_serial_jtag http_parser lwip)
endif()

if(NOT XH_APP_TEST STREQUAL "off")
    set(uart_dep esp_driver_uart)
endif()

idf_component_register(SRCS "main.c" "network.c" "wifi-scan.c" "web.c" "ota.c"
                            "pd-policy.c" "pd.c" "wheel.c" "light-api.c"
                            "settings-policy.c" "settings-store.c" "settings.c"
                            "power-policy.c" "power-control.c" "power-selftest.c" "power.c" "light.c"
    PRIV_REQUIRES app_update esp_http_server esp_wifi esp_netif esp_event nvs_flash
                  esp_driver_gpio esp_driver_ledc esp_driver_i2c esp_timer mbedtls
                  espressif__cjson espressif__mdns ${full_deps} ${scan_usb_dep} ${uart_dep})

if(NOT XH_APP_TEST STREQUAL "off")
    target_compile_definitions(${COMPONENT_LIB} PRIVATE XH_APP_TEST=1)
    if(XH_APP_TEST STREQUAL "r")
        target_compile_definitions(${COMPONENT_LIB} PRIVATE XH_APP_TEST_ROLLBACK=1)
    endif()
    target_sources(${COMPONENT_LIB} PRIVATE "app-test-board.c" "app-test-console.c")
else()
    target_sources(${COMPONENT_LIB} PRIVATE "board.c")
    if(XH_DEV_BOARD)
        target_compile_definitions(${COMPONENT_LIB} PRIVATE XH_DEV_BOARD=1)
    else()
        target_sources(${COMPONENT_LIB} PRIVATE "ch224q.c")
    endif()
    if(NOT XH_LOAD_BENCH)
        target_sources(${COMPONENT_LIB} PRIVATE "pdm-ledc.c")
    endif()
endif()

if(XH_LOAD_BENCH)
    target_sources(${COMPONENT_LIB} PRIVATE "bench.c")
    target_compile_definitions(${COMPONENT_LIB} PRIVATE XH_LOAD_BENCH=1)
else()
    target_sources(${COMPONENT_LIB} PRIVATE "lamp-control.c"
                   "homekit-policy.c" "homekit-store.c" "homekit.c")
endif()
if(NOT XH_BLE_LAB STREQUAL "off")
    target_sources(${COMPONENT_LIB} PRIVATE "ble-lab.c")
    target_compile_definitions(${COMPONENT_LIB} PRIVATE XH_BLE_LAB=1 XH_BLE_LAB_PROFILE="${XH_BLE_LAB}")
elseif(NOT XH_LOAD_BENCH)
    if(CONFIG_BT_NIMBLE_ATT_PREFERRED_MTU LESS 104)
        message(FATAL_ERROR "BLE OTA needs ATT MTU >= 104. Set CONFIG_BT_NIMBLE_ATT_PREFERRED_MTU=247 in the build sdkconfig.")
    endif()
    target_sources(${COMPONENT_LIB} PRIVATE "ble-control.c" "ble-protocol.c" "ble-ota.c")
    idf_build_get_property(ota_public XH_BLE_OTA_PUBLIC_KEY)
    set(signer "${CMAKE_CURRENT_SOURCE_DIR}/../ble_ota_sign.py")
    if(NOT ota_public)
        # Local development only. Never pass a release private key to the build.
        set(key_dir "${CMAKE_CURRENT_SOURCE_DIR}/../.ble-ota-keys")
        set(ota_public "${key_dir}/public.pem")
        if(NOT EXISTS "${ota_public}")
            file(MAKE_DIRECTORY "${key_dir}")
            execute_process(COMMAND "${PYTHON}" -B "${signer}" keygen
                            --private "${key_dir}/private.pem" --public "${ota_public}"
                            COMMAND_ERROR_IS_FATAL ANY)
        endif()
        message(STATUS "LAN and BLE OTA use the local development public key: ${ota_public}")
    endif()
    set(ota_key_header "${CMAKE_CURRENT_BINARY_DIR}/ble-ota-key.h")
    add_custom_command(OUTPUT "${ota_key_header}"
        COMMAND "${PYTHON}" -B "${signer}" header --public "${ota_public}" --output "${ota_key_header}"
        DEPENDS "${ota_public}" "${signer}" VERBATIM)
    target_sources(${COMPONENT_LIB} PRIVATE "${ota_key_header}")
    target_compile_definitions(${COMPONENT_LIB} PRIVATE XH_BLE_CONTROL=1)
endif()
if(XH_SCAN_DIAG)
    target_sources(${COMPONENT_LIB} PRIVATE "scan-diag.c")
    target_compile_definitions(${COMPONENT_LIB} PRIVATE XH_SCAN_DIAG=1)
endif()
if(XH_SCAN_AB)
    target_compile_definitions(${COMPONENT_LIB} PRIVATE XH_SCAN_AB=1)
endif()
if(XH_SCAN_USB)
    target_sources(${COMPONENT_LIB} PRIVATE "scan-usb.c")
    target_compile_definitions(${COMPONENT_LIB} PRIVATE XH_SCAN_USB=1)
endif()
if(XH_SCAN_AB OR XH_SCAN_USB)
    target_compile_definitions(${COMPONENT_LIB} PRIVATE XH_SCAN_ADV_CONTROL=1)
endif()

file(GLOB_RECURSE web_files CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/web/*")
idf_build_get_property(web_project XH_WEB_PROJECT)
set(asset_header "${CMAKE_CURRENT_BINARY_DIR}/web-assets.h")
add_custom_command(OUTPUT "${asset_header}"
    COMMAND "${PYTHON}" "${CMAKE_CURRENT_SOURCE_DIR}/pack-web.py"
            "${CMAKE_CURRENT_SOURCE_DIR}/web" "${asset_header}" "${web_project}"
    DEPENDS ${web_files} "${CMAKE_CURRENT_SOURCE_DIR}/pack-web.py" VERBATIM)
target_sources(${COMPONENT_LIB} PRIVATE "${asset_header}")
target_include_directories(${COMPONENT_LIB} PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
