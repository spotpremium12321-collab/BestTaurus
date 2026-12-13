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

    # 4. Success / failure candidates near 0x1077dcae0
    prologue = bytes.fromhex('ff4301d1f44f03a9fd7b04a9fd030191')
    w_start = va_to_off(0x1077dc000)
    w_end = va_to_off(0x1077e0000)
    p = w_start
    print('\nPrologues in 0x1077dc000..0x1077e0000:')
    while True:
        p = binary.find(prologue, p, w_end)
        if p < 0:
            break
        va = vm + p - fileoff
        print(' ', hex(va))
        p += 4
    print('\nDisassembly 0x1077dc8e0..0x1077dcb00:')
    for ins in dis.disasm(binary[va_to_off(0x1077dc8e0):va_to_off(0x1077dcb00)], 0x1077dc8e0):
        print(f'{ins.address:#x}: {ins.mnemonic} {ins.op_str}')
    print('\nDisassembly 0x1077dcb40..0x1077dd300 (first 80 insns):')
    for idx, ins in enumerate(dis.disasm(binary[va_to_off(0x1077dcb40):va_to_off(0x1077dd300)], 0x1077dcb40)):
        if idx >= 80:
            break
        print(f'{ins.address:#x}: {ins.mnemonic} {ins.op_str}')

    # 5. SPTOfflineManagerImplementation ObjC metadata + ivars + init method
    cls_name_off = binary.find(b'SPTOfflineManagerImplementation\0')
    if cls_name_off >= 0:
        cls_name_va = vm + cls_name_off - fileoff
        print('\nSPTOfflineManagerImplementation cstring VA:', hex(cls_name_va))
        # Search __objc_classlist or class_ro_t pointers referencing cls_name_va (either plain or chained)
        # In arm64 Mach-O chained fixups, low 36 or 43 bits = vm_off = va - 0x100000000 (if bit63==0 and bit62==0)
        target_off = cls_name_va - 0x100000000
        for segname, svm, svsz, sfo, sfs, _ in segments:
            if not segname.startswith(b'__DATA'):
                continue
            chunk = binary[sfo:sfo+sfs]
            for pos in range(0, len(chunk) - 8, 8):
                val = struct.unpack_from('<Q', chunk, pos)[0]
                if (val & 0x7fffffffff) == cls_name_va or (val & 0xfffffffff) == target_off:
                    ro_off = sfo + pos - 24
                    ro_va = svm + (pos - 24)
                    flags, start_iv, size_iv, res_iv, ivar_layout, name_p, base_meths, base_prots, ivars_p, weak_l, props_p = struct.unpack_from('<IIIIQQQQQQQ', binary, ro_off)
                    print(f'Candidate class_ro_t at {hex(ro_va)}: instanceStart={start_iv} instanceSize={size_iv} baseMeths={hex(base_meths)} ivars={hex(ivars_p)}')
                    def decode_ptr(p_val):
                        if p_val == 0:
                            return 0
                        if 0x100000000 <= p_val < 0x140000000:
                            return p_val
                        # chained rebase ptr: low 36 bits offset from 0x100000000 (or low 43 bits)
                        cand = 0x100000000 + (p_val & 0xffffffff)
                        if va_to_off(cand) is not None:
                            return cand
                        return 0
                    iv_va = decode_ptr(ivars_p)
                    if iv_va:
                        iv_off = va_to_off(iv_va)
                        entsize, count = struct.unpack_from('<II', binary, iv_off)
                        print(f'  Ivars ({count}):')
                        for j in range(min(count, 20)):
                            e_off = iv_off + 8 + j * entsize
                            off_ptr, n_ptr, t_ptr, align, sz = struct.unpack_from('<QQQII', binary, e_off)
                            o_va = decode_ptr(off_ptr)
                            n_va = decode_ptr(n_ptr)
                            t_va = decode_ptr(t_ptr)
                            iv_val = struct.unpack_from('<i', binary, va_to_off(o_va))[0] if o_va else -1
                            n_bytes = binary[va_to_off(n_va):binary.index(b'\0', va_to_off(n_va))].decode('utf-8', 'replace') if n_va else '?'
                            t_bytes = binary[va_to_off(t_va):binary.index(b'\0', va_to_off(t_va))].decode('utf-8', 'replace') if t_va else '?'
                            print(f'    +{iv_val:#x} {n_bytes} ({t_bytes})')
                    m_va = decode_ptr(base_meths)
                    if m_va:
                        m_off = va_to_off(m_va)
                        m_entsize, m_count = struct.unpack_from('<II', binary, m_off)
                        print(f'  Methods ({m_count}, entsize={m_entsize}):')
                        is_small = (m_entsize & 0x7fffffff) == 12
                        for j in range(min(m_count, 40)):
                            e_off = m_off + 8 + j * (m_entsize & 0x7fffffff)
                            if is_small:
                                n_rel, t_rel, imp_rel = struct.unpack_from('<iii', binary, e_off)
                                m_e_va = m_va + 8 + j * 12
                                # in small method lists, name_rel points to selref or cstring
                                n_target = m_e_va + n_rel
                                n_target_off = va_to_off(n_target)
                                # if selref, dereference
                                sel_ptr = decode_ptr(struct.unpack_from('<Q', binary, n_target_off)[0]) if n_target_off else 0
                                if sel_ptr and va_to_off(sel_ptr):
                                    s_off = va_to_off(sel_ptr)
                                    m_name = binary[s_off:binary.index(b'\0', s_off)].decode('utf-8', 'replace')
                                elif n_target_off:
                                    m_name = binary[n_target_off:binary.index(b'\0', n_target_off)].decode('utf-8', 'replace')
                                else:
                                    m_name = '?'
                                imp_va = m_e_va + 8 + imp_rel
                            else:
                                n_p, t_p, i_p = struct.unpack_from('<QQQ', binary, e_off)
                                n_va = decode_ptr(n_p)
                                imp_va = decode_ptr(i_p)
                                m_name = binary[va_to_off(n_va):binary.index(b'\0', va_to_off(n_va))].decode('utf-8', 'replace') if n_va else '?'
                            print(f'    {m_name} -> {hex(imp_va)}')
                            if 'initWithScheduler' in m_name or 'stateForTrackWithURL' in m_name or 'makeEntityAvailableOffline' in m_name:
                                ioff = va_to_off(imp_va)
                                if ioff:
                                    for idx, ins in enumerate(dis.disasm(binary[ioff:ioff+160], imp_va)):
                                        if idx >= 35:
                                            break
                                        print(f'      {ins.address:#x}: {ins.mnemonic} {ins.op_str}')

    # 6. Callers of setter (0x10999f300) and pointers to setter / OfflineManager C++ RTTI
    print('\nCallers (BL) of setter 0x10999f300:')
    target_va = 0x10999f300
    callers = []
    for off in range(fileoff, fileoff + filesize - 4, 4):
        w = struct.unpack_from('<I', binary, off)[0]
        if (w & 0xfc000000) == 0x94000000:
            imm = w & 0x03ffffff
            if imm & 0x02000000:
                imm -= 0x04000000
            pc = vm + off - fileoff
            if pc + imm * 4 == target_va:
                callers.append(pc)
    print('  BL hits:', [hex(c) for c in callers[:15]])

    print('\nOfflineManager RTTI / vtable candidates:')
    for m in re.finditer(rb'N7spotify[^\x00]{0,80}OfflineManager[^\x00]{0,60}', binary):
        s_va = vm + m.start() - fileoff
        print('  RTTI string:', hex(s_va), m.group().decode('utf-8', 'replace'))
        # find pointers to s_va in __DATA*
        t_off = s_va - 0x100000000
        for segname, svm, svsz, sfo, sfs, _ in segments:
            if not segname.startswith(b'__DATA'):
                continue
            chunk = binary[sfo:sfo+sfs]
            for pos in range(0, len(chunk) - 8, 8):
                val = struct.unpack_from('<Q', chunk, pos)[0]
                if (val & 0x7fffffffff) == s_va or (val & 0xfffffffff) == t_off:
                    ti_name_ref = svm + pos
                    print('    typeinfo name ref at', hex(ti_name_ref))
                    # typeinfo struct starts 8 bytes before name pointer (at ti_name_ref - 8)
                    ti_va = ti_name_ref - 8
                    ti_off = ti_va - 0x100000000
                    for seg2, svm2, _, sfo2, sfs2, _ in segments:
                        if not seg2.startswith(b'__DATA'):
                            continue
                        ch2 = binary[sfo2:sfo2+sfs2]
                        for p2 in range(0, len(ch2) - 8, 8):
                            v2 = struct.unpack_from('<Q', ch2, p2)[0]
                            if (v2 & 0x7fffffffff) == ti_va or (v2 & 0xfffffffff) == ti_off:
                                # vtable starts 8 bytes AFTER typeinfo pointer!
                                vtable_va = svm2 + p2 + 8
                                print('    -> vtable VA:', hex(vtable_va))
