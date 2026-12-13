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

# Disassembly is read-only. These 9.2.8 candidate addresses were obtained by
# the signature search above and must not be treated as a validated profile.
try:
    import capstone
except ImportError:
    print('Capstone unavailable; skipped candidate disassembly')
else:
    dis = capstone.Cs(capstone.CS_ARCH_ARM64, capstone.CS_MODE_ARM)
    for label, address, length in [
        ('candidate restriction setter', 0x10999f300, 160),
        ('candidate key provider', 0x1080e0de8, 160),
        ('candidate key request', 0x1077dcad4, 128),
    ]:
        if not vm <= address < vm + filesize:
            print(label, 'outside executable __TEXT')
            continue
        start = fileoff + address - vm
        print('\n', label, hex(address), 'first bytes', binary[start:start+16].hex())
        for instruction in dis.disasm(binary[start:start+length], address):
            print(f'{instruction.address:#x}: {instruction.mnemonic} {instruction.op_str}')

    def va_to_off(va):
        for name, s_vm, _, s_fo, s_fs, _ in segments:
            if s_vm <= va < s_vm + s_fs:
                return s_fo + va - s_vm
        return None

    # 1. Exact bytes for 9.2.8 provider_head (52B) and mapping_bytes (24B)
    prov_off = va_to_off(0x1080e0de8)
    map_off = va_to_off(0x1080e0e4c)
    print('\n9.2.8 provider_head (52B):', binary[prov_off:prov_off+52].hex())
    print('9.2.8 mapping_bytes (24B):', binary[map_off:map_off+24].hex())

    # 2. _dlsym stub
    import struct
    cursor = 32
    symtab = dysym = stubs = None
    text_sections = []
    for _ in range(struct.unpack_from('<I', binary, 16)[0]):
        cmd, length = struct.unpack_from('<II', binary, cursor)
        if cmd == 2:
            symtab = struct.unpack_from('<IIII', binary, cursor + 8)
        elif cmd == 0xB:
            dysym = struct.unpack_from('<IIIIIIIIIIIIIIIIII', binary, cursor + 8)
        elif cmd == 0x19:
            segname = binary[cursor+8:cursor+24].split(b'\0')[0]
            nsects = struct.unpack_from('<I', binary, cursor + 64)[0]
            for idx in range(nsects):
                sec = cursor + 72 + idx * 80
                sname = binary[sec:sec+16].split(b'\0')[0]
                s_addr, s_size = struct.unpack_from('<QQ', binary, sec + 32)
                s_off = struct.unpack_from('<I', binary, sec + 48)[0]
                if segname == b'__TEXT':
                    text_sections.append((sname.decode('utf-8', 'replace'), s_addr, s_size, s_off))
                    if sname == b'__stubs':
                        r1, r2 = struct.unpack_from('<II', binary, sec + 68)
                        stubs = (s_addr, s_size, r1, r2)
        cursor += length
    if symtab and dysym and stubs:
        s_addr, s_size, first_idx, width = stubs
        for i in range(s_size // width):
            sym_idx = struct.unpack_from('<I', binary, dysym[12] + 4 * (first_idx + i))[0]
            if sym_idx < symtab[1]:
                str_off = symtab[2] + struct.unpack_from('<I', binary, symtab[0] + 16 * sym_idx)[0]
                name = binary[str_off:binary.index(b'\0', str_off)]
                if name == b'_dlsym':
                    va = s_addr + i * width
                    off = va_to_off(va)
                    print(f'_dlsym stub: {hex(va)} bytes={binary[off:off+width].hex()}')
                    break

    # 3. Zero-filled __TEXT unsectioned caves >= 0x1000
    text_sections.sort(key=lambda x: x[3])
    print('__TEXT sections:', [(n, hex(a), hex(o), hex(sz)) for n, a, sz, o in text_sections])
    covered = [(o, o + sz) for _, _, sz, o in text_sections if sz > 0 and o > 0]
    gaps = []
    prev = max(cursor, fileoff)
    for gs, ge in covered:
        if gs > prev:
            gaps.append((prev, gs))
        prev = max(prev, ge)
    if fileoff + filesize > prev:
        gaps.append((prev, fileoff + filesize))
    for gs, ge in gaps:
        # find contiguous zero runs aligned to 0x100
        aligned = (gs + 0xff) & ~0xff
        if ge - aligned >= 0xa00 and all(b == 0 for b in binary[aligned:aligned+0xa00]):
            va = vm + aligned - fileoff
            print(f'Zero __TEXT cave gap: file {hex(aligned)}..{hex(ge)} (len {hex(ge-aligned)}), VA {hex(va)}, dist_setter={hex(abs(0x10999f300-va))}, dist_req={hex(abs(0x1077dcae0-va))}')

    # 1. Cstrings logged by vtable slots (+0x238, +0x250, +0x268, +0x270)
    print('\nSlot log cstrings:')
    for sva in [0x10bcb5505, 0x10bcb5fe0, 0x10bcb60a1, 0x10bcb6779]:
        soff = va_to_off(sva)
        if soff:
            end_s = binary.index(b'\0', soff)
            print(f'  {hex(sva)}: {binary[soff:end_s].decode("utf-8", "replace")!r}')

    # 2. OfflineReport setup before 0x106feadcc (0x106feab40..0x106feadd0)
    print('\nOfflineReport setup 0x106feab40..0x106feadd0:')
    ioff = va_to_off(0x106feab40)
    for ins in dis.disasm(binary[ioff:ioff+0x290], 0x106feab40):
        print(f'  {ins.address:#x}: {ins.mnemonic} {ins.op_str}')

    # 3. Fixed mask for ldr w?, [x?, #0x350] (0xfffffc00 == 0xb9435000) and ldr w?, [x?, #0x360] (0xb9436000)
    text_vm, text_fo, text_sz = text_sections[0][1], text_sections[0][3], text_sections[0][2]
    print('\nAll ldr w?, [x?, #0x350] in __text:')
    hits_350 = []
    for off in range(text_fo, text_fo + text_sz - 4, 4):
        w = struct.unpack_from('<I', binary, off)[0]
        if (w & 0xfffffc00) == 0xb9435000:
            hits_350.append(vm + off - fileoff)
    print('  count:', len(hits_350), [hex(h) for h in hits_350[:20]])
    for h in hits_350[:6]:
        print(f'  Around {hex(h)}:')
        ioff = va_to_off(h) - 0x40
        for ins in dis.disasm(binary[ioff:ioff+0xb0], h - 0x40):
            print(f'    {ins.address:#x}: {ins.mnemonic} {ins.op_str}')

    # 4. Also find callers (BL) of 0x1077dc950 (key request wrapper) and check 0x105e2e030..0x105e2e300
    print('\nBL callers of 0x1077dc950:')
    callers = []
    for off in range(text_fo, text_fo + text_sz - 4, 4):
        w = struct.unpack_from('<I', binary, off)[0]
        if (w & 0xfc000000) == 0x94000000:
            imm = w & 0x03ffffff
            if imm & 0x02000000:
                imm -= 0x04000000
            pc = vm + off - fileoff
            if pc + imm * 4 == 0x1077dc950:
                callers.append(pc)
    print(' ', [hex(c) for c in callers[:10]])
    for c in callers[:2]:
        print(f'  Around caller {hex(c)}:')
        ioff = va_to_off(c) - 0x60
        for ins in dis.disasm(binary[ioff:ioff+0xa0], c - 0x60):
            print(f'    {ins.address:#x}: {ins.mnemonic} {ins.op_str}')
