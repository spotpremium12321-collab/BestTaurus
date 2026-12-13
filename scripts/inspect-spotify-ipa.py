#!/usr/bin/env python3
"""Report Spotify IPA version, Mach-O encryption, and literal hook-class coverage."""
import pathlib
import plistlib
import re
import struct
import sys
import zipfile

ipa = pathlib.Path(sys.argv[1])
with zipfile.ZipFile(ipa) as archive:
    info_path = next(n for n in archive.namelist() if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist', n))
    info = plistlib.loads(archive.read(info_path))
    binary_path = info_path.rsplit('/', 1)[0] + '/' + info['CFBundleExecutable']
    binary = archive.read(binary_path)
    print('Bundle:', info.get('CFBundleIdentifier'), 'Version:', info.get('CFBundleShortVersionString'))
    print('Executable bytes:', len(binary))
    magic = struct.unpack_from('<I', binary)[0]
    if magic == 0xfeedfacf:
        off = 32
        ncmds = struct.unpack_from('<I', binary, 16)[0]
        for _ in range(ncmds):
            cmd, size = struct.unpack_from('<II', binary, off)
            if size < 8 or off + size > len(binary):
                raise ValueError('Invalid Mach-O load command')
            if cmd in (0x21, 0x2c):
                print('Mach-O encryption cryptid:', struct.unpack_from('<I', binary, off + 16)[0])
            off += size
    else:
        print('Encryption check: unsupported Mach-O layout', hex(magic))

hooks = {}
for path in pathlib.Path('tweak/Sources').rglob('*.x'):
    for name in re.findall(r'^%hook\s+([A-Za-z_][A-Za-z_0-9]*)', path.read_text(errors='replace'), re.M):
        if name.startswith('_TtC') or name.startswith('SPT') or name.startswith('HUB'):
            hooks.setdefault(name, []).append(str(path))
missing = [(name, paths) for name, paths in sorted(hooks.items()) if name.encode() not in binary]
print('Literal hook names present:', len(hooks) - len(missing), '/', len(hooks))
print('Not found as literal strings (not proof a hook is broken):')
for name, paths in missing:
    print(name, ', '.join(paths))

print('\n--- Endpoint & Premium/Badge probe ---')
for term in [
    'nebula/v1/configuration/attributes',
    'nebula',
    'configuration/attributes',
    'remote-config-resolver',
    'v1/bootstrap',
    'bootstrap',
    'v1/customize',
    'customize',
    'GetYourPremiumBadge',
    'GetPremiumPlanRow',
    'GetPlanOverview',
    'YourPremiumBadge',
    'pam-view-service',
    'SPTCoreProductState',
    'SPTAuthSessionImplementation',
    'OauthAccessTokenBridge',
]:
    print(f'{term}: {term.encode() in binary}')

for label, pattern in [
    ('URLs/paths with nebula|bootstrap|customize|attributes|remote-config|ucs',
     rb'[A-Za-z0-9_./:-]*(?:nebula|bootstrap|customize|configuration/attributes|remote-config-resolver|ucs/v\d|pam-view-service|GetYourPremiumBadge|GetPremiumPlanRow|GetPlanOverview)[A-Za-z0-9_./:-]*'),
    ('Frameworks in IPA', None),
]:
    if pattern is None:
        frameworks = [n for n in archive.namelist() if '/Frameworks/' in n and n.endswith('.framework/' + n.rsplit('/', 2)[-2].replace('.framework', ''))]
        print('Framework binaries:', len(frameworks), frameworks[:20])
        continue
    matches = sorted({m.decode('utf-8', 'replace') for m in re.findall(pattern, binary)})
    print(f'{label} ({len(matches)}):')
    for m in matches[:60]:
        print(' ', m)
