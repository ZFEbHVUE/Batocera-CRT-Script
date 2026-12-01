#!/usr/bin/env python3
"""Short-lived X11 worker. SDL and our Xlib error handler never share a process."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

from pcmanfm_backend import (X11, Rect, crt_guard, file_lock, log, runtime_lock,
                            select_profile, read_config, save_profile, target)


def start_pcmanfm(directory='/userdata'):
    env = os.environ.copy()
    env.pop('SDL_X11_WINDOW_TYPE', None)
    env.update(XDG_MENU_PREFIX='batocera-', XDG_CONFIG_DIRS='/etc/xdg', XDG_CACHE_HOME='/tmp/xdg_cache')
    # Keep RPC stdout exclusively JSON. PCManFM diagnostics go to the normal tool log.
    return subprocess.Popen(['pcmanfm', directory], env=env, stdout=sys.stderr)


class Session:
    def __init__(self, x, parent):
        self.x, self.parent = x, parent
        self.m = x.monitor()
        crt_guard(self.m)
        self.raw = read_config()
        self.profile_key, values = select_profile(self.raw, self.m)
        self.offsets = values if values is not None else [0, 0, 0, 0]
        target(self.m, self.offsets)
        self.proc = self.wid = self.snap = self.preview = None
        self.ui = None
        self.ui_compact = False
        self.background = None

    def close_background(self):
        if self.background is not None:
            self.x.close_backdrop(self.background)
            self.background = None

    def window_diagnostics(self, reason):
        result = {'reason': reason, 'ui': self.ui, 'preview': self.wid, 'background': self.background}
        try:
            result['active'] = self.x.prop(self.x.root, '_NET_ACTIVE_WINDOW')
            result['stack'] = self.x.prop(self.x.root, '_NET_CLIENT_LIST_STACKING')
            for label, wid in (('ui',self.ui),('preview',self.wid),('background',self.background)):
                if wid is None: continue
                result[label+'_state'] = dict(rect=self.x.geometry(wid).__dict__,
                    states=[self.x.atom_name(a) for a in self.x.states(wid)],
                    extents=self.x.prop(wid,'_NET_FRAME_EXTENTS'),pid=self.x.prop(wid,'_NET_WM_PID'))
        except Exception as exc: result['inspection_error'] = str(exc)
        log('WINDOW_DIAGNOSTICS '+json.dumps(result,sort_keys=True))

    def focus_panel(self, closing=False):
        """Openbox can raise the adjusted client above an ABOVE-only SDL panel."""
        if not self.ui_compact or self.ui is None: return
        x, ui = self.x, self.ui
        if x.prop(ui, '_NET_WM_PID') != [self.parent]:
            raise RuntimeError('Control panel ownership changed')
        if self.wid is not None and not closing:
            x.verify(self.wid, self.proc.pid)
            if x.atom('_NET_WM_STATE_ABOVE') not in x.states(self.wid):
                x.message(self.wid, '_NET_WM_STATE', [1, x.atom('_NET_WM_STATE_ABOVE'), 0, 2])
        def visible_and_active():
            stack = x.prop(x.root, '_NET_CLIENT_LIST_STACKING')
            above = closing or self.wid is None or (ui in stack and self.wid in stack and stack.index(ui) == stack.index(self.wid)+1)
            background = (closing or self.background is None or self.wid is None or
                          (self.background in stack and self.wid in stack and
                           stack.index(self.background)+1 == stack.index(self.wid)))
            return above and background and x.prop(x.root, '_NET_ACTIVE_WINDOW') == [ui]
        if visible_and_active(): return
        x.message(ui, '_NET_WM_STATE', [1, x.atom('_NET_WM_STATE_ABOVE'), 0, 2])
        if not closing and self.background is not None and self.wid is not None:
            x.place_backdrop(self.background, self.wid)
        x.message(ui, '_NET_RESTACK_WINDOW', [2, 0, 0])
        x.message(ui, '_NET_ACTIVE_WINDOW', [2, 0, 0])
        # Requests are asynchronous: let this one ordered batch settle.
        # Resending the batch before every read can observe its intermediate
        # ordering forever even though the final ordering is already correct.
        end = time.monotonic()+2
        while time.monotonic() < end:
            if visible_and_active(): return
            time.sleep(.02)
        active = x.prop(x.root, '_NET_ACTIVE_WINDOW')
        reason = 'preview_background_order_timeout' if active == [ui] else 'control_panel_focus_timeout'
        self.window_diagnostics(reason)
        if active == [ui]: raise RuntimeError('Preview background order could not be verified')
        raise RuntimeError('Control panel visibility/focus could not be restored')

    def check(self, focus=True):
        crt_guard(self.m)
        if self.x.monitor() != self.m: raise RuntimeError('Display changed; close and reopen the tool')
        if self.proc is not None:
            if self.proc.poll() is not None: raise RuntimeError('Preview closed; reopen calibration')
            self.x.verify(self.wid, self.proc.pid)
        if focus: self.focus_panel()

    def info(self):
        from pcmanfm_launcher_patch import LAUNCHER, NEW
        from pcmanfm_backend import read_config as read_file
        try: hooked = NEW in (read_file(LAUNCHER) or b'')
        except OSError: hooked = False
        return {'output': self.m.name, 'width': self.m.rect.w, 'height': self.m.rect.h,
                'key': self.m.key, 'offsets': self.offsets,
                'hook_installed': hooked,
                'background_window': self.background,
                'workarea': self.x.prop(self.x.root, '_NET_WORKAREA'),
                'pcmanfm_windows': self.x.pc_windows()}

    def begin(self):
        self.check()
        if self.proc is not None: raise RuntimeError('Preview already running')
        before = self.x.pc_windows()
        if before: raise RuntimeError('Close all F1 / PCManFM windows before calibration')
        self.preview = Path(tempfile.mkdtemp(prefix='pcmanfm-preview-'))
        for name in ('bios', 'roms', 'saves', 'system'):
            (self.preview / name).mkdir()
        self.background = self.x.backdrop(self.m.rect)
        self.proc = start_pcmanfm(str(self.preview))
        self.wid = self.x.wait_new(before, self.proc.pid, self.proc)
        self.snap = self.x.snapshot(self.wid)
        # The background and preview need the same layer to stack together over
        # an existing ABOVE client. Snapshot first; restore removes this state.
        self.x.message(self.wid, '_NET_WM_STATE', [1, self.x.atom('_NET_WM_STATE_ABOVE'), 0, 2])
        self.x.place_backdrop(self.background, self.wid)
        self.x.apply(self.wid, self.proc.pid, self.m, self.offsets)
        log(f'Preview started: {self.m.key}; pid={self.proc.pid}; window={self.wid:#x}')
        return self.info()

    def apply(self, values):
        self.check()
        if self.wid is None: raise RuntimeError('No active preview')
        target(self.m, values)
        try:
            self.x.apply(self.wid, self.proc.pid, self.m, values)
        except Exception:
            # A WM may partially accept a request. Retain only verified values.
            try: self.x.apply(self.wid, self.proc.pid, self.m, self.offsets)
            except Exception as recovery:
                raise RuntimeError('Preview recovery failed. Close and reopen the tool.') from recovery
            raise
        finally:
            self.focus_panel()
        self.offsets = list(values)
        log(f'Preview adjusted: {self.offsets}; panel focus/stack verified')
        return self.info()

    def place_ui(self, wid, width, height, compact):
        # SDL may destroy/recreate its native window on a mode transition.
        # Validate the new ID before consulting panel focus or stacking.
        self.check(focus=False)
        x = self.x
        end = time.monotonic() + 2
        while wid not in x.windows() and time.monotonic() < end: time.sleep(.02)
        if wid == self.wid or x.prop(wid, '_NET_WM_PID') != [self.parent]:
            raise RuntimeError('Editor window ownership could not be verified')
        self.ui, self.ui_compact = wid, compact
        rect = Rect((self.m.rect.w-width)//2, (self.m.rect.h-height)//2, width, height) if compact else self.m.rect
        x.unmaximize(wid)
        x.remove_border(wid)
        if x.move(wid, rect) != rect: raise RuntimeError('Editor panel size was refused')
        x.message(wid, '_NET_WM_STATE', [1, x.atom('_NET_WM_STATE_ABOVE'), 0, 2])
        x.message(wid, '_NET_ACTIVE_WINDOW', [2, 0, 0])
        self.focus_panel()
        if not compact and self.proc is None: self.close_background()
        return True

    def save(self):
        self.check()
        if self.wid is None or self.x.geometry(self.wid) != target(self.m, self.offsets):
            raise RuntimeError('Preview geometry changed before saving')
        self.raw = save_profile(self.m, self.offsets, expected=self.raw)
        log(f'Saved profile: {self.m.key} {self.offsets}')
        return True

    def end(self, keep_background=False):
        """Never signal arbitrary/delegated PCManFM processes."""
        proc = self.proc
        if proc is not None and proc.poll() is None:
            if self.wid is not None:
                try:
                    self.x.verify(self.wid, proc.pid)
                    # Do not restore stale coordinates after a display change.
                    if self.snap is not None and self.x.monitor() == self.m:
                        self.x.restore(self.wid, proc.pid, self.snap)
                        self.focus_panel(closing=True)
                except Exception as exc: log(f'Preview restore: {exc}')
                try:
                    self.x.verify(self.wid, proc.pid)
                    self.x.message(self.wid, '_NET_CLOSE_WINDOW', [0, 2])
                    proc.wait(timeout=3)
                except Exception as exc: log(f'Preview close unverified: {exc}')
            else:
                log('Unidentified preview left untouched; close PCManFM manually')
        closed = proc is None or proc.poll() is not None
        if self.preview is not None and closed:
            shutil.rmtree(self.preview)
            self.preview = None
        # If still open keep the sample path until process exit, never delete files being displayed.
        if not closed:
            self.close_background()
            raise RuntimeError('Close the remaining PCManFM preview manually before continuing')
        self.proc = self.wid = self.snap = None
        if not keep_background: self.close_background()
        return True


def main():
    lock = None
    session = None
    try:
        lock = file_lock(Path('/tmp/pcmanfm-crt-editor.lock'), blocking=False)
        with runtime_lock(), X11() as x:
            session = Session(x, os.getppid())
            try:
                for line in sys.stdin:
                    try:
                        if len(line) > 8192: raise ValueError('Request too large')
                        request = json.loads(line)
                        command = request['command']
                        if command == 'info': value = session.info()
                        elif command == 'begin': value = session.begin()
                        elif command == 'check': session.check(); value = True
                        elif command == 'apply': value = session.apply(request['values'])
                        elif command == 'ui': value = session.place_ui(int(request['window']), int(request['width']), int(request['height']), bool(request['compact']))
                        elif command == 'save': value = session.save()
                        elif command == 'end': value = session.end(keep_background=True)
                        else: raise ValueError('Unknown command')
                        result = {'ok': True, 'value': value}
                    except Exception as exc:
                        log(f'Worker: {exc}')
                        result = {'ok': False, 'error': str(exc)}
                    print(json.dumps(result), flush=True)
            finally:
                try: session.end()
                except Exception as exc: log(f'Worker cleanup: {exc}')
    except Exception as exc:
        print(json.dumps({'ok': False, 'error': str(exc)}), flush=True)
        return 1
    finally:
        if lock is not None: lock.close()
    return 0


def place_own_ui(arguments):
    """Recovery menu placement; no preview, settings, lock or hardware mutations."""
    try:
        wid,width,height,xpos,ypos=map(int,arguments)
        with X11() as x:
            root=x.geometry(x.root);rect=Rect(xpos,ypos,width,height)
            if min(width,height)<1 or min(xpos,ypos)<0 or xpos+width>root.w or ypos+height>root.h:
                raise RuntimeError('Invalid menu bounds')
            end=time.monotonic()+2
            while wid not in x.windows() and time.monotonic()<end:time.sleep(.02)
            if x.prop(wid,'_NET_WM_PID') != [os.getppid()]:raise RuntimeError('Menu ownership not verified')
            x.unmaximize(wid);x.remove_border(wid)
            if x.move(wid,rect)!=rect:raise RuntimeError('Menu bounds not accepted')
            x.message(wid,'_NET_WM_STATE',[1,x.atom('_NET_WM_STATE_ABOVE'),0,2])
            x.message(wid,'_NET_ACTIVE_WINDOW',[2,0,0])
        return 0
    except Exception as exc:
        log('Menu placement failed: '+str(exc));print(str(exc));return 1


if __name__ == '__main__':
    if len(sys.argv)==7 and sys.argv[1]=='--place-ui':sys.exit(place_own_ui(sys.argv[2:]))
    sys.exit(main())
