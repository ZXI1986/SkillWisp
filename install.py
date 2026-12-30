"""Install a verified local build, keeping the previous app and settings for recovery."""
import os
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path
import re
SUPPORTED_EXISTING = re.compile(r'^0\.[2-9]\.\d+$')
SUPPORTED_INSTALL = re.compile(r'^0\.[4-9]\.\d+$')

HOME = Path.home()
APP = HOME/'Applications/skiiil.app'
STATE = HOME/'.codex/command-assistant'
BACKUPS = STATE/'rollback'
SOURCE = Path(__file__).resolve().parent/'build/skiiil.app'
LAUNCHER = HOME/'.codex/skills/command-assistant/scripts/assistant.py'
SETTINGS = 'recommendation.json'
FILES = (SETTINGS, 'preferences.json', 'workflows.json', 'inventory.json', 'skillwisp-vectors.json', 'skiiil-vectors-v4.json')


def run(*cmd):
    return subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL).strip()


def version(app):
    if app.is_symlink() or not app.is_dir():
        raise ValueError('Invalid app path')
    run('/usr/bin/codesign', '--verify', '--strict', '--deep', app)
    data = plistlib.loads((app/'Contents/Info.plist').read_bytes())
    if (data.get('CFBundleIdentifier') != 'io.github.zxi1986.SkillWisp'
            or data.get('CFBundleExecutable') != app.stem):
        raise ValueError('Unexpected application')
    return data['CFBundleShortVersionString']


def running():
    executable = tuple(str(APP.parent/(n+'.app')/'Contents/MacOS'/n) for n in ('skiiil','SkillWisp'))
    lines = run('/bin/ps', '-axo', 'pid=,comm=').splitlines()
    return [int(row.split(None, 1)[0]) for row in lines if row.strip().endswith(executable)
            and row.split(None, 1)[1] in executable]


def stop():
    for pid in running():
        if pid in running():
            os.kill(pid, signal.SIGTERM)
    for _ in range(30):
        if not running():
            return
        time.sleep(.1)
    raise RuntimeError('Please quit skiiil and try again')


def start(app):
    run('/usr/bin/open', app)
    for _ in range(40):
        if running():
            time.sleep(.6)
            if running():
                return
        time.sleep(.1)
    raise RuntimeError('Launch check failed')


def restore_settings(folder):
    file = STATE/SETTINGS
    if (folder/SETTINGS).is_file():
        with tempfile.NamedTemporaryFile(dir=STATE, delete=False) as temp:
            temp.write((folder/SETTINGS).read_bytes())
        os.replace(temp.name, file)
    elif file.exists():
        file.rename(folder/'migrated-settings.json')


def snapshot(folder):
    for name in FILES:
        path = STATE/name
        if path.is_symlink():
            raise ValueError('Unexpected settings link')
        if path.is_file():
            shutil.copy2(path, folder/name)
    for record in (STATE/'usage').glob('????-??.json'):
        if record.is_file() and not record.is_symlink():
            (folder/'usage').mkdir(exist_ok=True)
            shutil.copy2(record, folder/'usage'/record.name)
    if LAUNCHER.is_file() and not LAUNCHER.is_symlink():
        shutil.copy2(LAUNCHER, folder/'launcher.py')


def link_center(folder, release, target):
    # Only update the known path and version guard. Never replace a custom launcher.
    saved = folder/'launcher.py'
    if not saved.exists() or LAUNCHER.is_symlink():
        return
    text = saved.read_text()
    guards = (
        "info.get('CFBundleShortVersionString')=='0.3.0'",
        "info.get('CFBundleShortVersionString') in ('0.3.0', '0.4.0')",
        "info.get('CFBundleShortVersionString') in ('0.3.0', '0.4.0', '0.5.0')",
    )
    paths = ["Path.home()/'Applications/"+name+".app/Contents'" for name in ('SkillWisp','skiiil')]
    if (sum(text.count(t) for t in paths)!=1 or sum(text.count(g) for g in guards)!=1
            or 'io.github.zxi1986.SkillWisp' not in text):
        return
    current_guard = next(g for g in guards if g in text)
    target_guard = guards[2] if release=='0.5.0' else guards[1] if release=='0.4.0' else guards[0]
    replacement = text.replace(current_guard, target_guard)
    replacement = replacement.replace(next(t for t in paths if t in text),
                                      "Path.home()/'Applications/"+target.name+"/Contents'")
    if replacement == text:
        return
    compile(replacement, str(LAUNCHER), 'exec')
    if LAUNCHER.read_text() != text:
        raise RuntimeError('Launcher changed during upgrade')
    with tempfile.NamedTemporaryFile('w',dir=LAUNCHER.parent,delete=False) as tmp:
        tmp.write(replacement)
    shutil.copymode(LAUNCHER,tmp.name)
    os.replace(tmp.name,LAUNCHER)
    return replacement


def existing(folder):
    apps = [folder/name for name in (APP.name, 'SkillWisp.app')]
    if any(p.is_symlink() for p in apps) or all(p.exists() for p in apps):
        raise ValueError('Conflicting application paths')
    return next((p for p in apps if p.exists()), None)


def install(rollback=None):
    os.umask(0o077)
    old = existing(APP.parent)
    if (old and not SUPPORTED_EXISTING.fullmatch(version(old))):
        raise ValueError('Unsupported existing app')
    source = SOURCE
    if rollback:
        if rollback.resolve().parent != BACKUPS.resolve() or rollback.is_symlink() or not rollback.name.startswith('skillwisp-'):
            raise ValueError('Invalid backup')
        source = existing(rollback)
        if not source:
            raise ValueError("Backup has no app")
    target = APP.parent/source.name
    release = version(source)
    if not (SUPPORTED_EXISTING if rollback else SUPPORTED_INSTALL).fullmatch(release):
        raise ValueError('Unsupported build')
    APP.parent.mkdir(parents=True, exist_ok=True)
    BACKUPS.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix='.skillwisp-', dir=APP.parent))/target.name
    run('/usr/bin/ditto', source, stage)
    if version(stage) != release:
        raise ValueError('Staged version mismatch')
    folder = Path(tempfile.mkdtemp(prefix='skillwisp-'+time.strftime('%Y%m%d-%H%M%S-'), dir=BACKUPS))
    print('Backup', folder, flush=True)
    was_running = bool(running())
    stop()
    linked = None
    try:
        snapshot(folder)
        if old:
            old.rename(folder/old.name)
    except BaseException:
        if old and was_running and old.exists():
            start(old)
        raise
    try:
        stage.rename(target)
        if rollback:
            restore_settings(rollback)
        else:
            run('/usr/bin/python3', '-I', APP/'Contents/Resources/Center/scripts/assistant.py',
                'migrate', 'upgrade' if old or (folder/SETTINGS).exists() else 'new')
        linked = link_center(folder,release,target)
        if version(target) != release:
            raise ValueError('Installed version mismatch')
        start(target)
    except BaseException:
        stop()
        if target.exists():
            target.rename(folder/'failed.app')
        if old:
            (folder/old.name).rename(old)
        restore_settings(folder)
        if linked and LAUNCHER.is_file() and not LAUNCHER.is_symlink() and LAUNCHER.read_text()==linked:
            shutil.copy2(folder/'launcher.py',LAUNCHER)
        for name in ('inventory.json','skiiil-vectors-v4.json'):
            if (folder/name).is_file():
                shutil.copy2(folder/name,STATE/name)
            elif (STATE/name).is_file():
                (STATE/name).rename(folder/('failed-'+name))
        if was_running and old:
            start(old)
        raise
    print('Installed skiiil', release, target)


if __name__ == '__main__':
    if len(sys.argv) == 1:
        install()
    elif len(sys.argv) == 3 and sys.argv[1] == '--rollback':
        install(Path(sys.argv[2]))
    else:
        raise SystemExit('Usage: python3 install.py [--rollback BACKUP_FOLDER]')

