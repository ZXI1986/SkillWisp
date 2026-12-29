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

HOME = Path.home()
APP = HOME/'Applications/SkillWisp.app'
STATE = HOME/'.codex/command-assistant'
BACKUPS = STATE/'rollback'
SOURCE = Path(__file__).resolve().parent/'build/SkillWisp.app'
SETTINGS = 'recommendation.json'
FILES = (SETTINGS, 'preferences.json', 'workflows.json', 'inventory.json', 'skillwisp-vectors.json')


def run(*cmd):
    return subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL).strip()


def version(app):
    if app.is_symlink() or not app.is_dir():
        raise ValueError('Invalid app path')
    run('/usr/bin/codesign', '--verify', '--strict', '--deep', app)
    data = plistlib.loads((app/'Contents/Info.plist').read_bytes())
    if (data.get('CFBundleIdentifier') != 'io.github.zxi1986.SkillWisp'
            or data.get('CFBundleExecutable') != 'SkillWisp'):
        raise ValueError('Unexpected application')
    return data['CFBundleShortVersionString']


def running():
    executable = str(APP/'Contents/MacOS/SkillWisp')
    lines = run('/bin/ps', '-axo', 'pid=,comm=').splitlines()
    return [int(row.split(None, 1)[0]) for row in lines if row.strip().endswith(executable)
            and row.split(None, 1)[1] == executable]


def stop():
    for pid in running():
        if pid in running():
            os.kill(pid, signal.SIGTERM)
    for _ in range(30):
        if not running():
            return
        time.sleep(.1)
    raise RuntimeError('Please quit SkillWisp and try again')


def start():
    run('/usr/bin/open', APP)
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


def install(rollback=None):
    os.umask(0o077)
    old = APP.exists()
    if APP.is_symlink() or (old and version(APP) not in ('0.2.0', '0.3.0')):
        raise ValueError('Unsupported existing app')
    source = SOURCE
    if rollback:
        if rollback.resolve().parent != BACKUPS.resolve() or rollback.is_symlink() or not rollback.name.startswith('skillwisp-'):
            raise ValueError('Invalid backup')
        source = rollback/APP.name
    release = version(source)
    if release not in (('0.2.0', '0.3.0') if rollback else ('0.3.0',)):
        raise ValueError('Unsupported build')
    APP.parent.mkdir(parents=True, exist_ok=True)
    BACKUPS.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix='.skillwisp-', dir=APP.parent))/APP.name
    run('/usr/bin/ditto', source, stage)
    if version(stage) != release:
        raise ValueError('Staged version mismatch')
    folder = Path(tempfile.mkdtemp(prefix='skillwisp-'+time.strftime('%Y%m%d-%H%M%S-'), dir=BACKUPS))
    print('Backup', folder, flush=True)
    for name in FILES:
        path = STATE/name
        if path.is_symlink():
            raise ValueError('Unexpected settings link')
        if path.is_file():
            shutil.copy2(path, folder/name)
    was_running = bool(running())
    stop()
    if old:
        APP.rename(folder/APP.name)
    try:
        stage.rename(APP)
        if rollback:
            restore_settings(rollback)
        else:
            run('/usr/bin/python3', '-I', APP/'Contents/Resources/Center/scripts/assistant.py',
                'migrate', 'upgrade' if old or (folder/SETTINGS).exists() else 'new')
        if version(APP) != release:
            raise ValueError('Installed version mismatch')
        start()
    except BaseException:
        stop()
        if APP.exists():
            APP.rename(folder/'failed.app')
        if old:
            (folder/APP.name).rename(APP)
        restore_settings(folder)
        if was_running and old:
            start()
        raise
    print('Installed SkillWisp', release, APP)


if __name__ == '__main__':
    if len(sys.argv) == 1:
        install()
    elif len(sys.argv) == 3 and sys.argv[1] == '--rollback':
        install(Path(sys.argv[2]))
    else:
        raise SystemExit('Usage: python3 install.py [--rollback BACKUP_FOLDER]')

