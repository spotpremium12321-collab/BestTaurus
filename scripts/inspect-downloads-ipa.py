#!/usr/bin/env python3
"""Read-only comparison of verified Downloads signatures with a supplied Spotify IPA.

Matches are leads for reverse engineering, never authorization to patch or a new profile.
"""
import pathlib
import plistlib
import re
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'extension/Downloads/tools'))
from native_profiles import PROFILES
from patch_native_restrictions import layout
from patch_key_request_mode import ORIGINAL

with zipfile.ZipFile(sys.argv[1]) as archive:
    info_path = next(n for n in archive.namelist() if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist', n))
    info = plistlib.loads(archive.read(info_path))
    binary = archive.read(info_path.rsplit('/', 1)[0] + '/' + info['CFBundleExecutable'])

_, _, segments, uuid = layout(binary)
text = next(s for s in segments if s[0] == b'__TEXT')
_, vm, _, fileoff, filesize, _ = text
print('Downloads static probe — Spotify', info.get('CFBundleShortVersionString'))
print('Executable UUID:', uuid.hex() if uuid else 'missing')
print('Offline manager class string:', b'SPTOfflineManagerImplementation' in binary)
print('Offline Esperanto service string:', b'spotify.offline_esperanto.proto.Offline' in binary)

def report(label, pattern, mask=None):
    # Search a fixed anchor, then check the remaining bytes including wildcards.
    mask = mask or bytes([255]) * len(pattern)
    anchors = [(len(m.group()), m.start(), m.group()) for m in re.finditer(b'\xff+', mask)]
    if not anchors:
        raise ValueError('No fixed anchor')
    _, index, _ = max(anchors)
    end = index
    while end < len(mask) and mask[end] == 255:
        end += 1
    anchor = pattern[index:end]
    hits, pos = [], fileoff
    while True:
        pos = binary.find(anchor, pos, fileoff + filesize)
        if pos < 0:
            break
        start = pos - index
        if fileoff <= start and start + len(pattern) <= fileoff + filesize and (start - fileoff) % 4 == 0:
            if all(((binary[start+i] ^ pattern[i]) & mask[i]) == 0 for i in range(len(pattern))):
                hits.append(hex(vm + start - fileoff))
        pos += 1
    print(label + ':', len(hits), 'matches', ', '.join(hits[:12]))

report('Old request window exact', ORIGINAL)
for profile in PROFILES:
    report(profile.version + ' provider prologue', profile.provider_head)
    report(profile.version + ' provider mapping', profile.mapping_bytes)
    # The BL displacement is build-specific; preserve its opcode but not its target.
    report(profile.version + ' setter window (masked branch)', profile.setter_bytes,
           b'\xff\xff\xff\xff\x00\x00\x00\xfc' + b'\xff' * 8)
print('These are candidate matches only; no binary modifications have been made.')
