#include "NativeQuotaLayout.h"
#include <assert.h>
#include <stdio.h>

static void put32(uint8_t *buffer, size_t offset, int32_t value) { memcpy(buffer + offset, &value, sizeof(value)); }
static void put64(uint8_t *buffer, size_t offset, int64_t value) { memcpy(buffer + offset, &value, sizeof(value)); }

int main(void) {
    uint8_t object[0x400] = {0};
    const size_t bases[] = {SAPQuotaLegacyBase, SAPQuota928CandidateBase};
    for (size_t i = 0; i < sizeof(bases) / sizeof(*bases); i++) {
        size_t base = bases[i];
        put32(object, base, 1000); put64(object, base + 8, 3600);
        put32(object, base + 0x10, 50); put64(object, base + 0x18, 7200);
        put64(object, base + 0x20, 1800);
        SAPQuotaFields fields;
        assert(SAPDecodeQuotaFields(object + base, sizeof(object) - base, &fields));
        assert(fields.musicLimit == 1000 && fields.musicDuration == 3600);
        assert(fields.episodeLimit == 50 && fields.episodeDuration == 7200 && fields.audiobookDuration == 1800);
        assert(!SAPDecodeQuotaFields(object + base, SAPQuotaFieldBytes - 1, &fields));
        put32(object, base, -1);
        assert(!SAPDecodeQuotaFields(object + base, SAPQuotaFieldBytes, &fields));
        put32(object, base, 1); put64(object, base + 8, (int64_t)INT32_MAX + 1);
        assert(!SAPDecodeQuotaFields(object + base, SAPQuotaFieldBytes, &fields));
    }
    assert(!SAPDecodeQuotaFields(NULL, 0, NULL));
#if SAP_SPOTIFY_928
    assert(SAPQuotaBase == 0x350);
#else
    assert(SAPQuotaBase == 0x2b8);
#endif
    puts("PASS: legacy and candidate 9.2.8 quota field decoding");
}
