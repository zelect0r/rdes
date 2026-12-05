#!/usr/bin/env python3
"""Compare the committed ZIP artefacts with their source files."""
import os
import stat
import sys
import zipfile

ROOT = os.getcwd()
FAILED = []


def mode_of(info):
    return stat.S_IMODE(info.external_attr >> 16)


def check_archive(zip_name, expected):
    path = os.path.join(ROOT, zip_name)
    if not os.path.isfile(path):
        FAILED.append(f"{zip_name}: missing")
        return
    with zipfile.ZipFile(path) as zf:
        actual = {i.filename: i for i in zf.infolist()}
        for arc, (src, mode) in expected.items():
            if arc not in actual:
                FAILED.append(f"{zip_name}: missing entry {arc}")
                continue
            info = actual[arc]
            src_path = os.path.join(ROOT, src)
            if not os.path.isfile(src_path):
                FAILED.append(f"{zip_name}: source missing for {arc}: {src}")
                continue
            with open(src_path, 'rb') as f:
                data = f.read()
            got = zf.read(arc)
            if got != data:
                FAILED.append(f"{zip_name}: content differs for {arc}")
            if mode_of(info) != mode:
                FAILED.append(
                    f"{zip_name}: mode differs for {arc}: "
                    f"{mode_of(info):o} != {mode:o}"
                )
        extra = sorted(set(actual) - set(expected))
        if extra:
            FAILED.append(f"{zip_name}: unexpected entries {', '.join(extra)}")


check_archive('root-on.zip', {
    'META-INF/com/google/android/update-binary': (
        'recovery/root-on/META-INF/com/google/android/update-binary', 0o755),
    'META-INF/com/google/android/updater-script': (
        'recovery/root-on/META-INF/com/google/android/updater-script', 0o644),
})

check_archive('rdes.zip', {
    'module.prop': ('rdes/module.prop', 0o644),
    'customize.sh': ('rdes/customize.sh', 0o755),
    'action.sh': ('rdes/action.sh', 0o755),
    'tools/webui.sh': ('rdes/tools/webui.sh', 0o755),
    'tools/patch-orangefox.sh': ('tools/patch-orangefox.sh', 0o755),
    'tools/payload_dump': ('rdes/tools/payload_dump', 0o755),
    'webroot/index.html': ('rdes/webroot/index.html', 0o644),
    'webroot/i18n.js': ('rdes/webroot/i18n.js', 0o644),
    'webroot/banner.webp': ('rdes/webroot/banner.webp', 0o644),
    'README.md': ('rdes/README.md', 0o644),
    'assets/root-on.zip': ('root-on.zip', 0o644),
})

if FAILED:
    print('ZIP check failed:', file=sys.stderr)
    for line in FAILED:
        print(f'  {line}', file=sys.stderr)
    sys.exit(1)
print('ZIP OK: rdes.zip and root-on.zip match their sources')
