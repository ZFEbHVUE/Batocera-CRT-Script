#!/usr/bin/env python3
"""F1 hook for confirmed v44 installation; no overlay saving or Openbox edits."""
import argparse, os, tempfile, stat
from pathlib import Path
from pcmanfm_backend import file_lock, read_config, sync_dir

LAUNCHER=Path('/usr/bin/filemanagerlauncher')
BACKUP=Path('/userdata/system/pcmanfm-filemanagerlauncher.original')
OLD=b'DISPLAY=${DISPLAY:-:0.0} pcmanfm /userdata'
NEW=b'if [ -x /userdata/system/Batocera-CRT-Script/Geometry_modeline/pcmanfm_tool.sh ]; then DISPLAY=${DISPLAY:-:0.0} /userdata/system/Batocera-CRT-Script/Geometry_modeline/pcmanfm_tool.sh --launch; else DISPLAY=${DISPLAY:-:0.0} pcmanfm /userdata; fi'

def patched(data):
    lines=data.splitlines(keepends=True)
    matches=[i for i,line in enumerate(lines) if line.rstrip(b'\r\n')==OLD]
    if len(matches)!=1 or NEW in data: raise ValueError('Unrecognized launcher; inspect manually')
    i=matches[0]; lines[i]=lines[i].replace(OLD,NEW,1); return b''.join(lines)

def atomic(path,data,mode):
    fd,tmp=tempfile.mkstemp(prefix='.pcmanfm-',dir=path.parent)
    try:
        with os.fdopen(fd,'wb') as f: f.write(data); f.flush(); os.fsync(f.fileno())
        os.chmod(tmp,mode); os.replace(tmp,path)
        sync_dir(path.parent)
        if read_config(path) != data: raise RuntimeError('File write did not verify')
    finally:
        if os.path.exists(tmp): os.unlink(tmp)


def check_installed(launcher=LAUNCHER, backup=BACKUP):
    """Read-only verification; explicit paths also serve the installer's fixtures."""
    launcher, backup = Path(launcher), Path(backup)
    if launcher.is_symlink() or backup.is_symlink():
        raise RuntimeError('Refusing symlink')
    original = read_config(backup)
    if original is None or read_config(launcher) != patched(original):
        raise RuntimeError('PCManFM F1 hook or original backup does not verify')
    if not stat.S_IMODE(launcher.stat().st_mode) & 0o111:
        raise RuntimeError('PCManFM F1 launcher is not executable')

def apply_action(action):
    if LAUNCHER.is_symlink() or BACKUP.is_symlink(): raise RuntimeError('Refusing symlink')
    data=read_config(LAUNCHER); mode=stat.S_IMODE(LAUNCHER.stat().st_mode)
    original=read_config(BACKUP)
    installed=original is not None and data==patched(original)
    if action=='check':
        if installed: print('Hook installed (overlay persistence not inferred)')
        else: patched(data); print('Stock launcher signature matches')
    elif action=='install':
        if installed: print('Hook already installed; original retained'); return
        updated=patched(data)
        if original is not None and original!=data: raise RuntimeError('Backup differs; inspect manually')
        if not BACKUP.exists(): atomic(BACKUP,data,0o600)
        atomic(LAUNCHER,updated,mode)
        if LAUNCHER.read_bytes()!=updated: raise RuntimeError('Hook verification failed')
        print('Temporary hook installed; overlay NOT saved')
    else:
        if data==original: print('Already stock'); return
        # Older installs have no own backup. A recognized stock command needs
        # no restoration; also preserve a newer stock launcher after OS updates.
        try: patched(data)
        except ValueError: pass
        else: print('Stock launcher already present; left unchanged'); return
        if original is None: raise RuntimeError('Original launcher backup missing')
        if data!=patched(original): raise RuntimeError('Launcher changed; refusing overwrite')
        atomic(LAUNCHER,original,mode)
        if LAUNCHER.read_bytes()!=original: raise RuntimeError('Restore verification failed')
        print('Original launcher restored; overlay NOT saved')


def main():
    p=argparse.ArgumentParser(); p.add_argument('action',choices=['check','install','restore']); args=p.parse_args()
    with file_lock(BACKUP.with_name(BACKUP.name+'.lock')):
        apply_action(args.action)

if __name__=='__main__': main()
