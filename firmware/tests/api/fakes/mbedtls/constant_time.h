#pragma once

#include <string.h>

// Host-only equality stub. The ESP build links the real Mbed TLS routine.
#define mbedtls_ct_memcmp memcmp
