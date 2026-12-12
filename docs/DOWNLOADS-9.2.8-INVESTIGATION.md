# Spotify 9.2.8 Downloads investigation

Status: **unsupported; do not enable the existing native patch profile.**

The read-only probe in `scripts/inspect-downloads-ipa.py` ran through the
`inspect_release` workflow against the supplied decrypted Spotify 9.2.8 IPA.
Executable UUID: `2a0f170d0bcb30119aa4c7830f500060`. Results are candidates,
not a validated runtime ABI or proof of offline entitlement.

The 9.1.90/9.1.94 implementation uses a guarded native restriction setter,
a key-request mode adjustment, trace boundaries and a companion library. It
also checks the offline manager's exact UUID, vtable, setter bytes and native
object layout before it reads fields or calls the setter.

The 9.2.8 binary has a unique candidate setter at `0x10999f300` and a unique
old key-request instruction window at `0x1077dcad4`. The setter's disassembly
reads music-limit related fields at `manager+0x350` and `manager+0x358`, and
other restriction fields at `+0x360`, `+0x368` and `+0x370`. The existing
`NativeOffline.m` reads its quota structure starting at `manager+0x2b0` and
expects the music-limit fields at `+0x2b8` and `+0x2c0`. This is concrete
binary evidence that the old structure layout cannot simply be reused.

Before enabling Downloads on this build, independently establish the manager
vtable, all relevant counters and queue offsets, the setter's call semantics,
key callback locations, dlsym binding and safe trampoline regions. Generate a
new UUID-specific profile and guarded headers, run the packaging regressions,
and test manager setup, queueing, offline playback and account authorization on
a device. The presence of a string or matching instructions alone is not proof
that the feature works. Do not infer server-side license availability from the
local patches.

`NativeQuotaLayout.h` isolates the shared restriction-field decoder and records
the candidate base separately from the legacy base. The runtime still selects
only the legacy base: recording and testing a candidate is not activation.
`harness/downloads/quota_layout_test.c` tests both synthetic layouts, short input
and invalid values; it does not validate actual manager objects on a device.
