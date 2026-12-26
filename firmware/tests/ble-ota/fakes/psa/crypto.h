#pragma once
// Exercise the same streaming SHA-256 input and finish checks on the host.
#include <sodium/crypto_hash_sha256.h>
#include <assert.h>

typedef crypto_hash_sha256_state psa_hash_operation_t;
#define PSA_HASH_OPERATION_INIT {0}
#define PSA_SUCCESS 0
#define PSA_ALG_SHA_256 1
#define psa_hash_setup(op, algorithm) (assert((algorithm) == PSA_ALG_SHA_256), crypto_hash_sha256_init(op))
#define psa_hash_update crypto_hash_sha256_update
#define psa_hash_abort(op) ((void)0)
static inline int psa_hash_finish(psa_hash_operation_t *op, uint8_t *out, size_t len, size_t *written)
{
    assert(len >= crypto_hash_sha256_BYTES);
    *written = crypto_hash_sha256_BYTES;
    return crypto_hash_sha256_final(op, out);
}
