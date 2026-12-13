#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

// Restriction-setter disassembly places these five fields in the same order
// on 9.1.90/9.1.94 (base 0x2b8) and 9.2.8 (base 0x350).
enum {
    SAPQuotaLegacyBase = 0x2b8,
    SAPQuota928Base = 0x350,
    SAPQuota928CandidateBase = SAPQuota928Base,
#if SAP_SPOTIFY_928
    SAPQuotaBase = SAPQuota928Base,
#else
    SAPQuotaBase = SAPQuotaLegacyBase,
#endif
    SAPQuotaFieldBytes = 0x28
};
typedef struct {
    int32_t musicLimit, episodeLimit;
    int64_t musicDuration, episodeDuration, audiobookDuration;
} SAPQuotaFields;

static inline bool SAPDecodeQuotaFields(const uint8_t *bytes, size_t size, SAPQuotaFields *out) {
    if (!bytes || !out || size < SAPQuotaFieldBytes) return false;
    SAPQuotaFields value;
    memcpy(&value.musicLimit, bytes, 4);
    memcpy(&value.musicDuration, bytes + 8, 8);
    memcpy(&value.episodeLimit, bytes + 0x10, 4);
    memcpy(&value.episodeDuration, bytes + 0x18, 8);
    memcpy(&value.audiobookDuration, bytes + 0x20, 8);
    if (value.musicLimit < 0 || value.episodeLimit < 0 || value.musicDuration < 0 ||
        value.musicDuration > INT32_MAX || value.episodeDuration < 0 ||
        value.episodeDuration > INT32_MAX || value.audiobookDuration < 0 ||
        value.audiobookDuration > INT32_MAX) return false;
    *out = value;
    return true;
}
