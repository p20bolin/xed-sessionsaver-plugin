// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include <gio/gio.h>

typedef struct RecoveryKey RecoveryKey;

RecoveryKey *recovery_key_new (GError **error);
void recovery_key_free (RecoveryKey *key);
GBytes *recovery_key_wrap (RecoveryKey *key, const char *password, GError **error);
RecoveryKey *recovery_key_unlock (GBytes *header, const char *password, GError **error);
GBytes *recovery_key_seal (RecoveryKey *key, const char *name, const char *text, GError **error);
char *recovery_key_open (RecoveryKey *key, const char *name, GBytes *data, GError **error);
void recovery_key_remember (GBytes *header, const char *password, GError **error);
void recovery_key_forget (GBytes *header, GError **error);
void recovery_wipe (char *text);
