#!/usr/bin/env python3
"""Build a Maprisma Radio release: dist/maprisma-radio-<version>-x86_64.tar.gz and .sha256."""
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP_ID = 'com.maprisma.Radio'
APPLET_ID = 'io.github.ubruckhaus.CosmicMaprismaRadio'
BINARY = 'maprisma-radio'


def version() -> str:
    found = re.search(
        r'^version: ([0-9]+\.[0-9]+\.[0-9]+)',
        (ROOT / 'flutter_app/pubspec.yaml').read_text(),
        re.M,
    )
    if not found:
        sys.exit('no version in flutter_app/pubspec.yaml')
    return found.group(1)


def check_generated():
    subprocess.run([str(ROOT / 'tools/gen-translations')], check=True, stdout=subprocess.DEVNULL)
    changed = subprocess.run(
        ['git', 'status', '--porcelain', '--', 'packages'],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=True,
    ).stdout.strip()
    if changed:
        sys.exit(f'generated files were out of date (commit them first):\n{changed}')


def check_identity(src: Path, ver: str):
    cmake = (src / 'flutter_app/linux/CMakeLists.txt').read_text()
    if f'set(APPLICATION_ID "{APP_ID}")' not in cmake or f'set(BINARY_NAME "{BINARY}")' not in cmake:
        sys.exit('Unexpected application id or binary name in flutter_app/linux/CMakeLists.txt')
    if not re.search(rf'^version = "{re.escape(ver)}"', (src / 'bar/Cargo.toml').read_text(), re.M):
        sys.exit(f'bar/Cargo.toml is not version {ver}')
    core_pubspec = (src / 'packages/maprisma_radio_core/pubspec.yaml').read_text()
    if not re.search(rf'^version: {re.escape(ver)}$', core_pubspec, re.M):
        sys.exit(f'packages/maprisma_radio_core/pubspec.yaml is not version {ver}')
    meta = (src / f'packaging/{APP_ID}.metainfo.xml').read_text()
    if f'<release version="{ver}"' not in meta:
        sys.exit(f'The metainfo has no <release version="{ver}">: add it before building')


def put(source: Path, target: Path):
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, target)


def main():
    ver = version()
    check_generated()
    dist = ROOT / 'dist'
    dist.mkdir(exist_ok=True)
    files = subprocess.run(
        ['git', 'ls-files', '-z'],
        cwd=ROOT,
        check=True,
        capture_output=True,
    ).stdout.split(b'\0')

    with tempfile.TemporaryDirectory(prefix='release-', dir=dist) as temp:
        src = Path(temp) / 'src'
        for name in filter(None, files):
            rel = Path(name.decode())
            if not (ROOT / rel).is_file():
                continue
            (src / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / rel, src / rel)
        check_identity(src, ver)
        stage = Path(temp) / 'stage'
        env = {**os.environ, 'RADIO_BAR_TARGET_DIR': str(ROOT / 'bar/target')}
        subprocess.run(
            [str(src / 'tools/install-local'), '--stage', str(stage)],
            cwd=src,
            env=env,
            check=True,
        )
        bundle = stage / 'bundle'
        for need in (
            BINARY,
            'lib/libapp.so',
            'data/flutter_assets/version.json',
            'bin/maprisma-radio-tray',
            'bin/maprisma-radio-applet',
        ):
            if not (bundle / need).is_file():
                sys.exit(f'no {need} in the bundle')

        top = Path(temp) / f'{BINARY}-{ver}'
        shutil.copytree(bundle, top / 'app', symlinks=True)
        share = top / 'share'
        pack = stage / 'packaging'
        put(pack / f'{APP_ID}.desktop', share / f'applications/{APP_ID}.desktop')
        put(pack / f'bar/{APPLET_ID}.desktop', share / f'applications/{APPLET_ID}.desktop')
        put(pack / f'bar/{APPLET_ID}.Tray.desktop', share / f'autostart/{APPLET_ID}.Tray.desktop')
        put(pack / f'{APP_ID}.metainfo.xml', share / f'metainfo/{APP_ID}.metainfo.xml')
        put(pack / f'{APP_ID}.svg', share / f'icons/hicolor/scalable/apps/{APP_ID}.svg')
        put(pack / f'{APP_ID}-symbolic.svg', share / f'icons/hicolor/symbolic/apps/{APP_ID}-symbolic.svg')
        for icon in (
            f'{APPLET_ID}-symbolic.svg',
            f'{APPLET_ID}-active-symbolic.svg',
            f'{APPLET_ID}-scheduled-symbolic.svg',
        ):
            put(pack / f'bar/{icon}', share / f'icons/hicolor/scalable/apps/{icon}')
        shutil.copy2(src / 'LICENSE', top / 'LICENSE')

        archive = dist / f'{BINARY}-{ver}-x86_64.tar.gz'

        def owned(info):
            info.uid = info.gid = 0
            info.uname = info.gname = 'root'
            return info

        with tarfile.open(archive, 'w:gz') as tar:
            tar.add(top, arcname=top.name, filter=owned)

    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    (dist / f'{archive.name}.sha256').write_text(f'{digest}  {archive.name}\n')
    print(f'\n{archive}\nsha256 {digest}')


if __name__ == '__main__':
    main()
