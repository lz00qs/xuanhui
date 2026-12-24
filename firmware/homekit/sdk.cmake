# The lamp firmware includes HomeKit. Keep downloaded and patched sources out of
# the checkout. A different patch gets a fresh tree, even on an incremental build.
set(hap_commit 613f0a755eccfe7f1ec8f0163e70f151484e5d9b)
set(hap_archive "${CMAKE_BINARY_DIR}/esp-homekit-sdk.tar.gz")
set(hap_patch "${CMAKE_CURRENT_LIST_DIR}/sdk.patch")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${hap_patch}")
file(SHA256 "${hap_patch}" patch_hash)
string(SUBSTRING "${patch_hash}" 0 12 patch_id)
set(hap_dir "${CMAKE_BINARY_DIR}/hap-${patch_id}/esp-homekit-sdk-${hap_commit}")
if(NOT EXISTS "${hap_dir}/.prepared")
    file(DOWNLOAD "https://codeload.github.com/espressif/esp-homekit-sdk/tar.gz/${hap_commit}"
         "${hap_archive}" TLS_VERIFY ON
         EXPECTED_HASH SHA256=b65c89bb8c7165bd3a06f8035150daacd1f587499d1db36274c4a4339cf2ed78)
    file(ARCHIVE_EXTRACT INPUT "${hap_archive}" DESTINATION "${CMAKE_BINARY_DIR}/hap-${patch_id}")
    execute_process(COMMAND patch -p1 -i "${hap_patch}"
                    WORKING_DIRECTORY "${hap_dir}" COMMAND_ERROR_IS_FATAL ANY)
    file(TOUCH "${hap_dir}/.prepared")
endif()
list(APPEND EXTRA_COMPONENT_DIRS "${hap_dir}/components/homekit")
