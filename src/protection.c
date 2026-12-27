// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
#include "protection.h"
#include <glib/gi18n-lib.h>
#include <sodium.h>
#include <libsecret/secret.h>
#include <string.h>

#define KEY crypto_secretstream_xchacha20poly1305_KEYBYTES
#define STREAM crypto_secretstream_xchacha20poly1305_HEADERBYTES
#define OVERHEAD (STREAM + crypto_secretstream_xchacha20poly1305_ABYTES)
#define SALT crypto_pwhash_SALTBYTES

// Format 1 fixes the KDF profile. Never allocate from untrusted parameters.
// The prefix and salt are authenticated as additional data on the wrapped key.
#define PROFILE "XED1:argon2id13:3:67108864:"
#define PREFIX (sizeof (PROFILE) - 1)
#define HEADER (PREFIX + SALT + OVERHEAD + KEY)

struct RecoveryKey { unsigned char bytes[KEY]; };

static void invalid (GError **error) {
    g_set_error_literal (error, G_IO_ERROR, G_IO_ERROR_INVALID_DATA,
                         _ ("Recovery authentication failed. Check the password and store integrity."));
}

RecoveryKey *recovery_key_new (GError **error) {
    RecoveryKey *key = sodium_init () < 0 ? NULL : sodium_malloc (sizeof *key);
    if (!key) {
        g_set_error_literal (error, G_IO_ERROR, G_IO_ERROR_FAILED, _ ("Cannot initialize recovery encryption."));
        return NULL;
    }
    crypto_secretstream_xchacha20poly1305_keygen (key->bytes);
    return key;
}

void recovery_key_free (RecoveryKey *key) {
    sodium_free (key);
}

void recovery_wipe (char *text) {
    sodium_memzero (text, strlen (text));
}

// One independent, final message per immutable record. Authentication binds
// the record to its slot (current, previous, or the opaque object ID).
static gboolean seal (const unsigned char *key, const void *ad, gsize adlen,
                      const void *plain, gsize size, unsigned char *out) {
    crypto_secretstream_xchacha20poly1305_state state;
    gboolean ok = crypto_secretstream_xchacha20poly1305_init_push (&state, out, key) == 0 &&
        crypto_secretstream_xchacha20poly1305_push (&state, out + STREAM, NULL, plain, size,
            ad, adlen, crypto_secretstream_xchacha20poly1305_TAG_FINAL) == 0;
    sodium_memzero (&state, sizeof state);
    return ok;
}

static gboolean unseal (const unsigned char *key, const void *ad, gsize adlen,
                        const unsigned char *data, gsize size, void *out) {
    crypto_secretstream_xchacha20poly1305_state state;
    unsigned char tag;
    gboolean ok = size >= OVERHEAD &&
        crypto_secretstream_xchacha20poly1305_init_pull (&state, data, key) == 0 &&
        crypto_secretstream_xchacha20poly1305_pull (&state, out, NULL, &tag,
            data + STREAM, size - STREAM, ad, adlen) == 0 &&
        tag == crypto_secretstream_xchacha20poly1305_TAG_FINAL;
    sodium_memzero (&state, sizeof state);
    return ok;
}

GBytes *recovery_key_seal (RecoveryKey *key, const char *name, const char *text, GError **error) {
    gsize len = strlen (text);
    unsigned char *data = g_try_malloc (len + OVERHEAD);
    if (!data || !seal (key->bytes, name, strlen (name), text, len, data)) {
        g_free (data);
        g_set_error_literal (error, G_IO_ERROR, G_IO_ERROR_FAILED, _ ("Cannot encrypt recovery record."));
        return NULL;
    }
    return g_bytes_new_take (data, len + OVERHEAD);
}

char *recovery_key_open (RecoveryKey *key, const char *name, GBytes *bytes, GError **error) {
    gsize size;
    const unsigned char *data = g_bytes_get_data (bytes, &size);
    char *out = size >= OVERHEAD && size - OVERHEAD <= G_MAXINT ? g_try_malloc (size - OVERHEAD + 1) : NULL;
    if (!out || !unseal (key->bytes, name, strlen (name), data, size, out) ||
        !g_utf8_validate (out, size - OVERHEAD, NULL)) {
        g_free (out);
        invalid (error);
        return NULL;
    }
    out[size - OVERHEAD] = 0;
    return out;
}

static gboolean derive (const char *password, const unsigned char *salt, unsigned char *out) {
    return *password && crypto_pwhash (out, KEY, password, strlen (password), salt,
                                      3, 67108864, crypto_pwhash_ALG_ARGON2ID13) == 0;
}

GBytes *recovery_key_wrap (RecoveryKey *key, const char *password, GError **error) {
    unsigned char buf[HEADER], wrapping[KEY];
    memcpy (buf, PROFILE, PREFIX);
    randombytes_buf (buf + PREFIX, SALT);
    gboolean ok = derive (password, buf + PREFIX, wrapping) &&
        seal (wrapping, buf, PREFIX + SALT, key->bytes, KEY, buf + PREFIX + SALT);
    sodium_memzero (wrapping, KEY);
    if (!ok) {
        g_set_error_literal (error, G_IO_ERROR, G_IO_ERROR_FAILED, _ ("Cannot set the recovery password."));
        return NULL;
    }
    return g_bytes_new (buf, HEADER);
}

static const SecretSchema schema = {
    .name = "org.x.editor.SessionSaver.Recovery",
    .flags = SECRET_SCHEMA_NONE,
    .attributes = { { "header", SECRET_SCHEMA_ATTRIBUTE_STRING }, { NULL, 0 } }
};

// Keep only a store-specific wrapping key in Secret Service. A password
// change creates a new salt and a new lookup ID, even for the same password.
static RecoveryKey *unlock (GBytes *header, const char *password, gboolean remember, GError **error) {
    gsize size;
    const unsigned char *buf = g_bytes_get_data (header, &size);
    if (size != HEADER || memcmp (buf, PROFILE, PREFIX)) {
        invalid (error);
        return NULL;
    }
    RecoveryKey *key = recovery_key_new (error);
    if (!key) return NULL;
    unsigned char wrapping[KEY];
    g_autofree char *id = g_compute_checksum_for_bytes (G_CHECKSUM_SHA256, header);
    gboolean ok;
    if (password) {
        ok = derive (password, buf + PREFIX, wrapping);
    } else {
        char *token = secret_password_lookup_nonpageable_sync (&schema, NULL, error, "header", id, NULL);
        ok = token && strlen (token) == KEY * 2 &&
             sodium_hex2bin (wrapping, KEY, token, KEY * 2, NULL, NULL, NULL) == 0;
        if (token) secret_password_free (token);
    }
    ok = ok && unseal (wrapping, buf, PREFIX + SALT, buf + PREFIX + SALT, KEY + OVERHEAD, key->bytes);
    if (ok && remember) {
        char token[KEY * 2 + 1];
        sodium_bin2hex (token, sizeof token, wrapping, KEY);
        ok = secret_password_store_sync (&schema, SECRET_COLLECTION_DEFAULT, _ ("Xed recovery"),
                                         token, NULL, error, "header", id, NULL);
        sodium_memzero (token, sizeof token);
    }
    sodium_memzero (wrapping, KEY);
    if (!ok) {
        recovery_key_free (key);
        if (!error || !*error) invalid (error);
        return NULL;
    }
    return key;
}

RecoveryKey *recovery_key_unlock (GBytes *header, const char *password, GError **error) {
    return unlock (header, password, FALSE, error);
}

void recovery_key_remember (GBytes *header, const char *password, GError **error) {
    RecoveryKey *key = unlock (header, password, TRUE, error);
    if (key) recovery_key_free (key);
}

void recovery_key_forget (GBytes *header, GError **error) {
    g_autofree char *id = g_compute_checksum_for_bytes (G_CHECKSUM_SHA256, header);
    if (!secret_password_clear_sync (&schema, NULL, error, "header", id, NULL) &&
        (!error || !*error))
        g_set_error_literal (error, G_IO_ERROR, G_IO_ERROR_NOT_FOUND,
                             _ ("No unlocked keyring entry was removed."));
}
