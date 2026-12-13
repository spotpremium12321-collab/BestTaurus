"""Package checks use synthetic Mach-O metadata; real patch checks run on the built IPA."""
import plistlib
import struct
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "extension/Downloads/tools"))
import native_profiles as profiles
import patch_key_request_mode as key_patcher
import patch_native_restrictions as restrictions_patcher
import patch_native_trace as trace_patcher
import verify_downloads as verifier


def executable(load=True):
    command = b""
    if load:
        name = b"@rpath/SpotifyAudioProbe.dylib\0"
        size = (24 + len(name) + 7) & ~7
        command = (struct.pack("<IIIIII", 0xc, size, 24, 0, 0, 0) + name).ljust(size, b"\0")
    return struct.pack("<8I", 0xfeedfacf, 0x100000c, 0, 2, int(load), len(command), 0, 0) + command


class VerificationTests(unittest.TestCase):
    def fixture(self, directory, load=True, companion=True, bridge=True):
        path = Path(directory) / "fixture.ipa"
        with zipfile.ZipFile(path, "w") as archive:
            archive.writestr("Payload/Spotify.app/Info.plist", plistlib.dumps({
                "CFBundleShortVersionString": "9.1.90", "CFBundleExecutable": "Spotify"}))
            archive.writestr("Payload/Spotify.app/Spotify", executable(load))
            if companion:
                archive.writestr("Payload/Spotify.app/Frameworks/SpotifyAudioProbe.dylib",
                                 b"\xcf\xfa\xed\xfe" + (b"SAPTaurusBridge\0" if bridge else b"other library"))
        return path

    def test_load_command_paths_and_invalid_offsets(self):
        self.assertEqual(verifier.load_paths(executable()), ["@rpath/SpotifyAudioProbe.dylib"])
        bad = bytearray(executable())
        struct.pack_into("<I", bad, 40, len(bad))
        with self.assertRaisesRegex(ValueError, "Invalid dylib load path"):
            verifier.load_paths(bad)

    def test_companion_must_be_loaded_and_have_the_bridge(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(verifier, "verify_native", return_value="fbce22c17e1b3e0d9be866ff9291943e"):
            self.assertEqual(verifier.verify(self.fixture(directory))["verification"], "passed")
            for options, error in (({"load": False}, "load the Downloads companion"),
                                   ({"companion": False}, "companion is missing"),
                                   ({"bridge": False}, "Taurus bridge library")):
                with self.assertRaisesRegex(ValueError, error):
                    verifier.verify(self.fixture(directory, **options))

    def test_unrecognized_native_uuid_rejected(self):
        binary = struct.pack("<8I", 0xfeedfacf, 0x100000c, 0, 2, 1, 24, 0, 0)
        binary += struct.pack("<II", 0x1b, 24) + b"\0" * 16
        with self.assertRaisesRegex(ValueError, "UUID"):
            verifier.verify_native(binary)

    def test_profiles_branch_ranges_and_928_patch_roundtrip(self):
        import re
        for profile in profiles.PROFILES:
            for src, dst in (
                (profile.setter, profile.setter_cave),
                (profile.request, profile.key_cave),
                (profile.request, profile.trace_caves[0]),
                (profile.success, profile.trace_caves[1]),
                (profile.failure, profile.trace_caves[2]),
            ):
                self.assertLess(abs(dst - src), 0x8000000, f"{profile.version}: branch out of range {src:#x}->{dst:#x}")

        p = profiles.SPOTIFY_928
        vm_base = 0x100000000
        text_size = 0xd900000
        sym_off, indirect_off, str_off = 0xd8f4000, 0xd8f4100, 0xd8f4200
        text_sec = struct.pack("<16s16sQQIIIIIIII", b"__text", b"__TEXT", vm_base + 0x28000, 0xae5b000, 0x28000, 2, 0, 0, 0x80000400, 0, 0, 0)
        stubs_sec = struct.pack("<16s16sQQIIIIIIII", b"__stubs", b"__TEXT", p.dlsym, 12, p.dlsym - vm_base, 2, 0, 0, 0x80000408, 0, 12, 0)
        cmds = (
            struct.pack("<II", 0x1b, 24) + p.uuid
            + struct.pack("<II16sQQQQIIII", 0x19, 72 + 2 * 80, b"__TEXT", vm_base, text_size, 0, text_size, 5, 5, 2, 0)
            + text_sec
            + stubs_sec
            + struct.pack("<IIIIII", 2, 24, sym_off, 1, str_off, 16)
            + struct.pack("<20I", 0xB, 80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, indirect_off, 1, 0, 0, 0, 0)
        )
        binary = bytearray(text_size)
        struct.pack_into("<8I", binary, 0, 0xfeedfacf, 0x100000c, 0, 2, 4, len(cmds), 0, 0)
        binary[32:32 + len(cmds)] = cmds
        struct.pack_into("<I", binary, indirect_off, 0)
        struct.pack_into("<I", binary, sym_off, 1)
        binary[str_off:str_off + 8] = b"\0_dlsym\0"

        def write_at(va, data):
            pos = va - vm_base
            binary[pos:pos + len(data)] = data

        write_at(p.setter, p.setter_bytes)
        write_at(p.window, key_patcher.ORIGINAL)
        write_at(p.provider, p.provider_head)
        write_at(p.mapping, p.mapping_bytes)
        write_at(p.dlsym, p.dlsym_head)
        pts = {kind: orig for _, _, _, orig, kind in trace_patcher.points_for(p)}
        write_at(p.success, pts[1])
        write_at(p.failure, pts[2])

        key_h = (ROOT / "extension/Downloads/src/NativeKeyModePatch.h").read_text()
        trace_h = (ROOT / "extension/Downloads/src/NativeTracePatch.h").read_text()
        sec_k = key_h.split("#if SAP_SPOTIFY_928\n")[1].split("#elif")[0]
        sec_t = trace_h.split("#if SAP_SPOTIFY_928\n")[1].split("#elif")[0]

        def parse(src, name):
            return bytes(int(x, 16) for x in re.search(rf"{name}\[\]=\{{([^}}]+)\}}", src).group(1).split(","))

        key_blob = parse(sec_k, "SAPKeyModeTrampoline")
        trace_blobs = {0: parse(sec_t, "SAPTraceRequestCode"), 1: parse(sec_t, "SAPTraceSuccessCode"), 2: parse(sec_t, "SAPTraceFailureCode")}

        patched, _ = restrictions_patcher.patch(binary)
        patched, _ = key_patcher.patch(patched, runtime_selectable=False)
        with patch.object(trace_patcher, "trampoline", side_effect=lambda point, prof=p: trace_blobs[point[4]]), \
             patch.object(verifier, "trace_trampoline", side_effect=lambda point, prof=p: trace_blobs[point[4]]):
            patched, _ = trace_patcher.patch(patched)
            self.assertEqual(verifier.verify_native(patched), p.uuid.hex())


if __name__ == "__main__":
    unittest.main()
