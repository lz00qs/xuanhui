#pragma once
#include <stddef.h>
#include <stdint.h>
int hap_platform_keystore_delete_namespace(const char *, const char *);
int hap_platform_keystore_delete(const char *, const char *, const char *);
int hap_platfrom_keystore_erase_partition(const char *);
int hap_platform_keystore_get(const char *, const char *, const char *, uint8_t *, size_t *);
int hap_platform_keystore_set(const char *, const char *, const char *, const uint8_t *, size_t);
