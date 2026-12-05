#!/bin/sh
# Baut rdes.zip (APatch-Modul inkl. WebUI) und root-on.zip
# (OrangeFox Auto-Restore). root-on.zip wird zusätzlich als Asset ins Modul gepackt.
set -e
cd "$(dirname "$0")"

python3 - <<'PY'
import os, stat, zipfile

def add(z, path, arcname=None, mode=None):
    arcname = arcname or path
    zi = zipfile.ZipInfo.from_file(path, arcname)
    if mode is not None:
        zi.external_attr = (stat.S_IFREG | mode) << 16
    with open(path, 'rb') as f:
        z.writestr(zi, f.read())

def build(out, files):
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
        for src, arc, mode in files:
            add(z, src, arc, mode)
    print(out)

ub = 'recovery/root-on/META-INF/com/google/android/update-binary'
us = 'recovery/root-on/META-INF/com/google/android/updater-script'

# 1) Auto-Restore-ZIP für OrangeFox
build('root-on.zip', [
    (ub, 'META-INF/com/google/android/update-binary', 0o755),
    (us, 'META-INF/com/google/android/updater-script', 0o644),
])

# 2) Modul-ZIP - alles in einem: action.sh, WebUI, Helper, Asset
build('rdes.zip', [
    ('rdes/module.prop',                  'module.prop',                    0o644),
    ('rdes/customize.sh',                 'customize.sh',                   0o755),
    ('rdes/action.sh',                    'action.sh',                      0o755),
    ('rdes/tools/webui.sh',               'tools/webui.sh',                 0o755),
    ('tools/patch-orangefox.sh',           'tools/patch-orangefox.sh',       0o755),
    ('rdes/tools/payload_dump',           'tools/payload_dump',             0o755),
    ('rdes/webroot/index.html',           'webroot/index.html',             0o644),
    ('rdes/webroot/i18n.js',              'webroot/i18n.js',                0o644),
    ('rdes/webroot/banner.webp',          'webroot/banner.webp',            0o644),
    ('rdes/README.md',                    'README.md',                      0o644),
    ('root-on.zip',                              'assets/root-on.zip',             0o644),
])
PY
