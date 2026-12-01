#!/usr/bin/env python3
"""X11-only experimental PCManFM geometry. No global WM or display changes."""
import ctypes as C
from ctypes.util import find_library
from dataclasses import dataclass
import hashlib, json, os, re, stat, subprocess, sys, tempfile, time
from pathlib import Path
from contextlib import contextmanager

CONFIG = Path('/userdata/system/pcmanfm.geometry.json')
LOG = Path('/userdata/system/logs/pcmanfm_tool.log')
CRT_MARKER = Path('/userdata/system/videomodes.conf')
W = C.c_ulong
I = C.c_int
P = C.c_void_p


def log(msg):
    try:
        LOG.parent.mkdir(parents=True, exist_ok=True)
        with LOG.open('a') as f:
            f.write(time.strftime('%Y-%m-%d %H:%M:%S') + ' ' + str(msg) + '\n')
    except OSError:
        pass


@dataclass(frozen=True)
class Rect:
    x: int
    y: int
    w: int
    h: int


@dataclass(frozen=True)
class Monitor:
    name: str
    rect: Rect
    mode: str = ''

    @property
    def key(self):
        suffix = ':' + hashlib.sha256(self.mode.encode()).hexdigest()[:24] if self.mode else ''
        return f'{self.name}:{self.rect.w}x{self.rect.h}{suffix}'


def target(m, offsets):
    if len(offsets) != 4 or any(type(v) is not int or abs(v) > 999 for v in offsets):
        raise ValueError('Invalid offsets')
    x, y, dw, dh = offsets
    r = m.rect
    w, h = r.w + dw, r.h + dh
    if min(x, y) < 0 or min(w, h) < 64 or x+w > r.w or y+h > r.h:
        raise ValueError('Window must remain inside output (minimum 64x64)')
    return Rect(r.x+x, r.y+y, w, h)


def nudge(m, values, field, step):
    """Keep controls within meaningful bounds, including growing back to zero."""
    target(m, values)
    if field not in range(4) or type(step) is not int: raise ValueError('Invalid adjustment')
    result = list(values)
    proposed = result[field] + step
    if field < 2:
        result[field] = max(0, min(999, -result[field+2], proposed))
        status = '' if result[field] == proposed else 'Position limit. Shrink the size to make room.'
    else:
        extent = m.rect.w if field == 2 else m.rect.h
        result[field] = max(-999, 64-extent, min(0, proposed))
        position = field-2
        old_position = result[position]
        result[position] = min(result[position], -result[field])
        if result[position] != old_position: status = 'Position adjusted to keep the window on screen.'
        elif result[field] != proposed: status = 'Full size (0). Use Left / LB to shrink.' if result[field] == 0 else 'Minimum size reached.'
        else: status = ''
    target(m, result)
    return result, status


def read_config(path=CONFIG):
    """Bounded, regular files only; absent is distinct from corrupt."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return None
    with os.fdopen(fd, 'rb') as f:
        if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
            raise ValueError('Profile is not a regular file')
        raw = f.read(65537)
    if len(raw) > 65536:
        raise ValueError('Profile file is too large')
    return raw


def parse_profile_document(raw):
    if raw is None:
        return {}, {}
    data = json.loads(raw)
    if (not isinstance(data, dict) or type(data.get('version')) is not int
            or data['version'] not in (2, 3) or not isinstance(data.get('profiles'), dict)
            or len(data['profiles']) > 64):
        raise ValueError('Invalid profile file; not overwriting')
    for key, values in data['profiles'].items():
        if (not isinstance(key, str) or len(key) > 256 or not isinstance(values, list)
                or len(values) != 4 or any(type(v) is not int or abs(v) > 999 for v in values)):
            raise ValueError('Invalid profile record; not overwriting')
    modes = data.get('modes') if data['version'] == 3 else {}
    if (not isinstance(modes, dict) or not modes.keys() <= data['profiles'].keys()):
        raise ValueError('Invalid profile mode metadata; not overwriting')
    for key, record in modes.items():
        if (not isinstance(record, dict) or set(record) != {'name', 'rect', 'mode'}
                or not isinstance(record['name'], str) or not 1 <= len(record['name']) <= 128
                or not isinstance(record['mode'], str) or len(record['mode']) > 4096
                or not isinstance(record['rect'], list) or len(record['rect']) != 4
                or any(type(v) is not int for v in record['rect'])
                or min(record['rect'][:2]) < 0 or min(record['rect'][2:]) < 64
                or max(record['rect']) > 65535):
            raise ValueError('Invalid profile mode identity; not overwriting')
        monitor = Monitor(record['name'], Rect(*record['rect']), record['mode'])
        if monitor.key != key:
            raise ValueError('Profile mode identity does not match its key')
        target(monitor, data['profiles'][key])
    return data['profiles'], modes


def parse_profiles(raw):
    return parse_profile_document(raw)[0]


def same_clock_variant(saved, current):
    """Only tolerate a small clock-report difference; all other timing is exact."""
    if saved['name'] != current.name or saved['rect'] != [current.rect.x, current.rect.y, current.rect.w, current.rect.h]:
        return False
    try:
        a, b = json.loads(saved['mode']), json.loads(current.mode)
    except (ValueError, TypeError):
        return False
    if (not isinstance(a, list) or not isinstance(b, list) or len(a) != 2 or len(b) != 2
            or a[1] != b[1] or not isinstance(a[1], str)
            or any(not isinstance(t, list) or len(t) != 12
                   or any(type(v) is not int for v in t) for t in (a[0], b[0]))):
        return False
    left, right = a[0], b[0]
    if left[:2] + left[3:] != right[:2] + right[3:] or min(left[2], right[2]) <= 0:
        return False
    difference = abs(left[2] - right[2])
    return difference <= 10000 and difference * 1000 <= max(left[2], right[2])


def select_profile(raw, monitor):
    profiles, modes = parse_profile_document(raw)
    if monitor.key in profiles:
        return monitor.key, list(profiles[monitor.key])
    matches = [key for key, mode in modes.items() if same_clock_variant(mode, monitor)]
    if len(matches) > 1:
        raise ValueError('Multiple profiles match this clock variation; recalibrate this mode')
    if not matches:
        return None, None
    return matches[0], list(profiles[matches[0]])


def load_profiles(path=CONFIG):
    return parse_profiles(read_config(path))


def sync_dir(path):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try: os.fsync(fd)
    finally: os.close(fd)


def file_lock(path, blocking=True):
    import fcntl
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid() or st.st_nlink != 1 or st.st_mode & 0o022:
            raise RuntimeError('Unsafe lock file')
        fcntl.flock(fd, fcntl.LOCK_EX | (0 if blocking else fcntl.LOCK_NB))
        return os.fdopen(fd, 'r+b')
    except BaseException:
        os.close(fd)
        raise


@contextmanager
def runtime_lock():
    path = Path('/userdata/Batocera-CRT-Script-Backup/runtime-switch.lock')
    if any(p.is_symlink() for p in (path, *path.parents)):
        raise RuntimeError('Redirected CRT display lock')
    path.parent.mkdir(parents=True, exist_ok=True)
    with file_lock(path, blocking=False) as lock:
        check_runtime(lock.fileno())
        yield


def check_runtime(descriptor):
    """Support both the maintainer's guard and the cumulative live installation."""
    here = Path(__file__).resolve().parent
    guard = here / 'geometry_runtime_guard.py'
    modules = here / 'mode_switcher_modules'
    if any(p.is_symlink() for p in (guard, modules, *modules.parents)):
        raise RuntimeError('Redirected CRT recovery helper')
    if guard.is_file():
        from geometry_runtime_guard import check_runtime as existing_guard
        existing_guard(Path('/'), descriptor)
        return
    # Older cumulative checkpoints have the operation journal without the later
    # standalone Geometry guard. Run its existing lock/recovery checks in isolation.
    if not (modules / 'operation_journal.py').is_file():
        raise RuntimeError('Matching CRT recovery helpers are missing')
    code = ('import sys;from pathlib import Path;sys.path.insert(0,sys.argv[1]);'
            'import operation_journal as j;j.assert_operation_lock(Path("/"),int(sys.argv[2]));'
            'j.OperationStore().check();print("PCMANFM_RUNTIME_OK")')
    result = subprocess.run([sys.executable, '-I', '-B', '-c', code, str(modules), str(descriptor)],
                            pass_fds=(descriptor,), capture_output=True, text=True,
                            stdin=subprocess.DEVNULL, timeout=30)
    if result.returncode or result.stdout.splitlines()[-1:] != ['PCMANFM_RUNTIME_OK']:
        raise RuntimeError('CRT recovery check failed; resolve it before calibration: '+result.stderr[-500:])
    if Path('/userdata/Batocera-CRT-Script-Backup/Geometry_Tool_Backup/operation').exists():
        raise RuntimeError('Finish Geometry recovery before PCManFM calibration')


_ANY = object()


def save_profile(m, offsets, path=CONFIG, expected=_ANY):
    target(m, offsets)
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    with file_lock(path.with_name(path.name + '.lock')):
        raw = read_config(path)
        if expected is not _ANY and raw != expected:
            raise RuntimeError('Settings changed since opening; reopen the tool')
        profiles, modes = parse_profile_document(raw)
        profiles[m.key] = list(offsets)
        modes[m.key] = dict(name=m.name, rect=[m.rect.x, m.rect.y, m.rect.w, m.rect.h], mode=m.mode)
        if len(profiles) > 64: raise ValueError('Profile limit reached')
        payload = (json.dumps({'version': 3, 'profiles': profiles, 'modes': modes}, indent=2, sort_keys=True) + '\n').encode()
        if len(payload) > 65536:
            raise ValueError('Profile file would be too large; not overwriting')
        parse_profile_document(payload)
        fd, name = tempfile.mkstemp(prefix='.pcmanfm-', dir=path.parent)
        try:
            with os.fdopen(fd, 'wb') as f:
                f.write(payload); f.flush(); os.fsync(f.fileno())
            os.replace(name, path)
            sync_dir(path.parent)
            if read_config(path) != payload: raise RuntimeError('Saved settings did not verify')
        finally:
            if os.path.exists(name): os.unlink(name)
        return payload


def crt_guard(m=None):
    if os.environ.get('WAYLAND_DISPLAY') or os.environ.get('XDG_SESSION_TYPE') == 'wayland':
        raise RuntimeError('Wayland is unsupported')
    if not CRT_MARKER.is_file():
        raise RuntimeError('CRT mode marker absent; refusing adjustment')
    if m is not None:
        modes = {(int(w), int(h)) for w, h in re.findall(r'(?m)^(\d+)x(\d+)\.', CRT_MARKER.read_text())}
        if (m.rect.w, m.rect.h) not in modes:
            raise RuntimeError('Current display size is absent from the CRT mode list')


class ClientMessage(C.Structure):
    _fields_ = [('type', I), ('serial', W), ('send_event', I), ('display', P),
                ('window', W), ('message_type', W), ('format', I), ('data', C.c_long * 5)]


class Event(C.Union):
    _fields_ = [('client', ClientMessage), ('pad', C.c_long * 24)]


class MonitorInfo(C.Structure):
    _fields_ = [('name', W), ('primary', I), ('automatic', I), ('noutput', I),
                ('x', I), ('y', I), ('width', I), ('height', I), ('mwidth', I), ('mheight', I), ('outputs', P)]


class ModeInfo(C.Structure):
    _fields_ = [('id', W), ('width', C.c_uint), ('height', C.c_uint), ('dotClock', W),
                *[(n, C.c_uint) for n in ('hSyncStart','hSyncEnd','hTotal','hSkew','vSyncStart','vSyncEnd','vTotal')],
                ('name', C.c_char_p), ('nameLength', C.c_uint), ('modeFlags', W)]


class Resources(C.Structure):
    _fields_ = [('timestamp', W), ('configTimestamp', W), ('ncrtc', I), ('crtcs', C.POINTER(W)),
                ('noutput', I), ('outputs', C.POINTER(W)), ('nmode', I), ('modes', C.POINTER(ModeInfo))]


class CrtcInfo(C.Structure):
    _fields_ = [('timestamp', W), ('x', I), ('y', I), ('width', C.c_uint), ('height', C.c_uint),
                ('mode', W), ('rotation', C.c_ushort), ('noutput', I), ('outputs', C.POINTER(W)),
                ('rotations', C.c_ushort), ('npossible', I), ('possible', C.POINTER(W))]


class WMHints(C.Structure):
    _fields_ = [('flags', C.c_long), ('input', I), ('initial_state', I),
                ('icon_pixmap', W), ('icon_window', W), ('icon_x', I), ('icon_y', I),
                ('icon_mask', W), ('window_group', W)]


def bind(lib, name, result, *args):
    f = getattr(lib, name); f.restype = result; f.argtypes = args; return f


class X11:
    def __init__(self):
        self.x = C.CDLL(find_library('X11') or 'libX11.so.6')
        self.rr = C.CDLL(find_library('Xrandr') or 'libXrandr.so.2')
        self.open = bind(self.x, 'XOpenDisplay', P, C.c_char_p)
        self.close = bind(self.x, 'XCloseDisplay', I, P)
        self.atom_fn = bind(self.x, 'XInternAtom', W, P, C.c_char_p, I)
        self.root_fn = bind(self.x, 'XDefaultRootWindow', W, P)
        self.free = bind(self.x, 'XFree', I, P)
        self.name_fn = bind(self.x, 'XGetAtomName', P, P, W)
        self.prop_fn = bind(self.x, 'XGetWindowProperty', I, P, W, W, C.c_long, C.c_long, I, W,
                            C.POINTER(W), C.POINTER(I), C.POINTER(W), C.POINTER(W), C.POINTER(P))
        self.geo_fn = bind(self.x, 'XGetGeometry', I, P, W, C.POINTER(W), C.POINTER(I), C.POINTER(I),
                           *([C.POINTER(C.c_uint)]*4))
        self.translate = bind(self.x, 'XTranslateCoordinates', I, P, W, W, I, I, C.POINTER(I), C.POINTER(I), C.POINTER(W))
        self.send = bind(self.x, 'XSendEvent', I, P, W, I, C.c_long, C.POINTER(Event))
        self.sync = bind(self.x, 'XSync', I, P, I)
        self.change_prop = bind(self.x, 'XChangeProperty', I, P, W, W, W, I, I, P, I)
        self.delete_prop = bind(self.x, 'XDeleteProperty', I, P, W, W)
        self.create_window = bind(self.x, 'XCreateSimpleWindow', W, P, W, I, I,
                                  C.c_uint, C.c_uint, C.c_uint, W, W)
        self.map_window = bind(self.x, 'XMapWindow', I, P, W)
        self.destroy_window = bind(self.x, 'XDestroyWindow', I, P, W)
        self.wm_hints = bind(self.x, 'XSetWMHints', I, P, W, C.POINTER(WMHints))
        self.monitors_fn = bind(self.rr, 'XRRGetMonitors', C.POINTER(MonitorInfo), P, W, I, C.POINTER(I))
        self.monitors_free = bind(self.rr, 'XRRFreeMonitors', None, C.POINTER(MonitorInfo))
        self.resources_fn = bind(self.rr, 'XRRGetScreenResourcesCurrent', C.POINTER(Resources), P, W)
        self.resources_free = bind(self.rr, 'XRRFreeScreenResources', None, C.POINTER(Resources))
        self.crtc_fn = bind(self.rr, 'XRRGetCrtcInfo', C.POINTER(CrtcInfo), P, C.POINTER(Resources), W)
        self.crtc_free = bind(self.rr, 'XRRFreeCrtcInfo', None, C.POINTER(CrtcInfo))
        self.output_prop = bind(self.rr, 'XRRGetOutputProperty', I, P, W, W, C.c_long, C.c_long,
                                I, I, W, C.POINTER(W), C.POINTER(I), C.POINTER(W), C.POINTER(W), C.POINTER(P))
        # Prevent Xlib's default process exit on a vanished client (BadWindow).
        self.errors = []
        class XError(C.Structure):
            _fields_ = [('type', I), ('display', P), ('resourceid', W), ('serial', W), ('error_code', C.c_ubyte), ('request_code', C.c_ubyte), ('minor_code', C.c_ubyte)]
        handler_type = C.CFUNCTYPE(I, P, C.POINTER(XError))
        self.handler = handler_type(lambda d, e: self.errors.append(e.contents.error_code) or 0)
        self.set_handler = bind(self.x, 'XSetErrorHandler', P, P)
        self.d = self.open(None)
        if not self.d: raise RuntimeError('Cannot open X display')
        self.old_handler = self.set_handler(C.cast(self.handler, P))
        self.root = self.root_fn(self.d)
        try:
            wm = self.prop(self.root, '_NET_SUPPORTING_WM_CHECK')
            if not wm or self.prop(wm[0], '_NET_WM_NAME').decode(errors='replace').lower() != 'openbox':
                raise RuntimeError('Only Openbox is supported')
            supported = self.prop(self.root, '_NET_SUPPORTED')
            if any(self.atom(a) not in supported for a in ('_NET_MOVERESIZE_WINDOW', '_NET_WM_STATE')):
                raise RuntimeError('Required EWMH features not supported')
        except Exception:
            self.__exit__(); raise

    def __enter__(self): return self
    def __exit__(self, *args):
        self.close(self.d); self.set_handler(self.old_handler)
    def atom(self, name): return self.atom_fn(self.d, name.encode(), 0)
    def atom_name(self, atom):
        p = self.name_fn(self.d, atom)
        if not p: raise RuntimeError('No monitor name')
        try: return C.string_at(p).decode()
        finally: self.free(p)

    def prop(self, wid, name):
        typ, count, after = W(), W(), W(); fmt = I(); data = P()
        self.errors.clear()
        rc = self.prop_fn(self.d, wid, self.atom(name), 0, 4096, 0, 0, C.byref(typ), C.byref(fmt), C.byref(count), C.byref(after), C.byref(data))
        try:
            if rc or self.errors or after.value: raise RuntimeError(f'Property read failed: {name} on {wid:#x}')
            if not data: return []
            if fmt.value == 8: return C.string_at(data, count.value)
            if fmt.value == 32: return list(C.cast(data, C.POINTER(W * count.value)).contents)
            return []
        finally:
            if data: self.free(data)

    def geometry(self, wid):
        root, child = W(), W(); x, y = I(), I(); w,h,b,d = [C.c_uint() for _ in range(4)]
        if not self.geo_fn(self.d, wid, C.byref(root), C.byref(x), C.byref(y), C.byref(w), C.byref(h), C.byref(b), C.byref(d)):
            raise RuntimeError('Window vanished')
        if not self.translate(self.d, wid, self.root, 0, 0, C.byref(x), C.byref(y), C.byref(child)):
            raise RuntimeError('Cannot translate window coordinates')
        return Rect(x.value,y.value,w.value,h.value)

    def monitor(self):
        n = I(); p = self.monitors_fn(self.d, self.root, 1, C.byref(n))
        try:
            if not p or n.value != 1: raise RuntimeError('Exactly one active RandR monitor required')
            m = p[0]; r = Rect(m.x,m.y,m.width,m.height)
            if m.noutput != 1: raise RuntimeError('Cloned or unidentified outputs are unsupported')
            if r != self.geometry(self.root): raise RuntimeError('Monitor must cover root framebuffer')
            output = C.cast(m.outputs, C.POINTER(W))[0]
            resources = self.resources_fn(self.d, self.root)
            if not resources: raise RuntimeError('Cannot read RandR modes')
            try:
                active = []
                for index in range(resources.contents.ncrtc):
                    crtc = self.crtc_fn(self.d, resources, resources.contents.crtcs[index])
                    if not crtc: raise RuntimeError('Cannot read RandR controller')
                    try:
                        c = crtc.contents
                        if c.mode:
                            if c.noutput != 1 or c.outputs[0] != output:
                                raise RuntimeError('Multiple active outputs or clones are unsupported')
                            active.append((c.mode, c.rotation))
                    finally: self.crtc_free(crtc)
                if len(active) != 1: raise RuntimeError('Exactly one active display controller required')
                mode_id, rotation = active[0]
                modes = [resources.contents.modes[i] for i in range(resources.contents.nmode)
                         if resources.contents.modes[i].id == mode_id]
                if len(modes) != 1: raise RuntimeError('Cannot identify current mode')
                mi = modes[0]
                timing = [mi.width, mi.height, mi.dotClock, mi.hSyncStart, mi.hSyncEnd, mi.hTotal,
                          mi.hSkew, mi.vSyncStart, mi.vSyncEnd, mi.vTotal, mi.modeFlags, rotation]
                typ, count, after, fmt, data = W(), W(), W(), I(), P()
                self.errors.clear()
                rc = self.output_prop(self.d, output, self.atom('EDID'), 0, 1024, 0, 0, 0,
                                      C.byref(typ), C.byref(fmt), C.byref(count), C.byref(after), C.byref(data))
                try:
                    if rc or self.errors or after.value: raise RuntimeError('Cannot inspect output EDID')
                    edid = C.string_at(data, count.value) if data and fmt.value == 8 else b''
                finally:
                    if data: self.free(data)
                fingerprint = json.dumps([timing, hashlib.sha256(edid).hexdigest() if edid else 'no-edid'])
                return Monitor(self.atom_name(m.name), r, fingerprint)
            finally: self.resources_free(resources)
        finally:
            if p: self.monitors_free(p)

    def windows(self): return self.prop(self.root, '_NET_CLIENT_LIST')
    def identity(self, wid):
        if wid not in self.windows(): return None
        cls = self.prop(wid, 'WM_CLASS')
        if not isinstance(cls, bytes) or 'pcmanfm' not in cls.decode(errors='replace').lower().strip('\0').split('\0'): return None
        if self.atom('_NET_WM_WINDOW_TYPE_NORMAL') not in self.prop(wid, '_NET_WM_WINDOW_TYPE'): return None
        if self.prop(wid, 'WM_TRANSIENT_FOR'): return None
        pid = self.prop(wid, '_NET_WM_PID')
        return pid[0] if len(pid)==1 else None
    def pc_windows(self):
        result = {}
        for wid in self.windows():
            try:
                pid = self.identity(wid)
                if pid: result[wid] = pid
            except RuntimeError: pass
        return result
    def verify(self, wid, pid):
        if self.identity(wid) != pid: raise RuntimeError('PCManFM identity changed')
    def message(self, wid, kind, values):
        e = Event(); e.client.type=33; e.client.display=self.d; e.client.window=wid
        e.client.message_type=self.atom(kind); e.client.format=32
        for i,v in enumerate(values): e.client.data[i]=v
        self.errors.clear()
        if not self.send(self.d,self.root,0,(1<<19)|(1<<20),C.byref(e)): raise RuntimeError('XSendEvent failed')
        self.sync(self.d,0)
        if self.errors: raise RuntimeError(f'X11 error {self.errors}')
    def states(self, wid): return set(self.prop(wid, '_NET_WM_STATE'))
    def property32(self, wid, name, kind, values):
        data = (W * len(values))(*values)
        self.errors.clear()
        self.change_prop(self.d, wid, self.atom(name), self.atom(kind), 32, 0,
                         C.cast(data, P), len(values))
        self.sync(self.d, 0)
        if self.errors: raise RuntimeError('Window property write failed: '+name)

    def motif(self, wid):
        values = self.prop(wid, '_MOTIF_WM_HINTS')
        if not isinstance(values, list) or (values and not 5 <= len(values) <= 64):
            raise RuntimeError('Unrecognized PCManFM decoration hints')
        return values

    def borderless(self, wid, pid):
        self.verify(wid, pid)
        self.remove_border(wid)

    def remove_border(self, wid):
        # Caller must establish ownership before using this lower-level helper.
        hints = self.motif(wid) or [0, 0, 0, 0, 0]
        hints[0] |= 2  # MWM_HINTS_DECORATIONS; preserve function/input flags.
        hints[2] = 0
        self.property32(wid, '_MOTIF_WM_HINTS', '_MOTIF_WM_HINTS', hints)
        end = time.monotonic()+1
        while time.monotonic() < end:
            if self.prop(wid, '_NET_FRAME_EXTENTS') == [0, 0, 0, 0]: return
            time.sleep(.02)
        raise RuntimeError('Openbox did not remove the preview window border')

    def backdrop(self, rect):
        """Our own opaque client, never a root-pixmap or Openbox configuration edit."""
        wid = self.create_window(self.d, self.root, rect.x, rect.y, rect.w, rect.h, 0, 0, 0)
        if not wid: raise RuntimeError('Cannot create preview background')
        try:
            self.property32(wid, '_NET_WM_PID', 'CARDINAL', [os.getpid()])
            self.property32(wid, '_NET_WM_WINDOW_TYPE', 'ATOM', [self.atom('_NET_WM_WINDOW_TYPE_UTILITY')])
            self.property32(wid, '_MOTIF_WM_HINTS', '_MOTIF_WM_HINTS', [2, 0, 0, 0, 0])
            self.property32(wid, '_NET_WM_STATE', 'ATOM',
                            [self.atom(a) for a in ('_NET_WM_STATE_BELOW','_NET_WM_STATE_SKIP_TASKBAR','_NET_WM_STATE_SKIP_PAGER')])
            hints = WMHints(); hints.flags = 3; hints.input = 0; hints.initial_state = 1
            self.wm_hints(self.d, wid, C.byref(hints))
            self.map_window(self.d, wid); self.sync(self.d, 0)
            end = time.monotonic()+2
            while time.monotonic() < end:
                if wid in self.windows() and self.geometry(wid) == rect: return wid
                time.sleep(.02)
            raise RuntimeError('Preview background did not cover the display')
        except BaseException:
            self.destroy_window(self.d, wid); self.sync(self.d, 0)
            raise

    def place_backdrop(self, backdrop, preview):
        # Openbox treats a Below restack as "bottom of layer", ignoring the
        # requested sibling. Raise our background, then the verified preview;
        # the caller raises its own controls last. No foreign client is changed.
        self.message(backdrop, '_NET_WM_STATE', [0, self.atom('_NET_WM_STATE_BELOW'), 0, 2])
        self.message(backdrop, '_NET_WM_STATE', [1, self.atom('_NET_WM_STATE_ABOVE'), 0, 2])
        self.message(backdrop, '_NET_RESTACK_WINDOW', [2, 0, 0])
        self.message(preview, '_NET_RESTACK_WINDOW', [2, 0, 0])

    def close_backdrop(self, wid):
        self.destroy_window(self.d, wid); self.sync(self.d, 0)
    def unmaximize(self, wid):
        for names in [('_NET_WM_STATE_FULLSCREEN',),('_NET_WM_STATE_MAXIMIZED_VERT','_NET_WM_STATE_MAXIMIZED_HORZ')]:
            atoms=[self.atom(a) for a in names]; self.message(wid,'_NET_WM_STATE',[0,*atoms,*([0] if len(atoms)==1 else []),2])
        forbidden={self.atom(a) for a in ('_NET_WM_STATE_FULLSCREEN','_NET_WM_STATE_MAXIMIZED_VERT','_NET_WM_STATE_MAXIMIZED_HORZ')}
        end=time.monotonic()+1
        while time.monotonic()<end:
            if not self.states(wid)&forbidden: return
            time.sleep(.02)
        raise RuntimeError('WM refused normal window state')
    def move(self, wid, rect):
        self.message(wid,'_NET_MOVERESIZE_WINDOW',[10 | (15<<8) | (2<<12),rect.x,rect.y,rect.w,rect.h])
        end=time.monotonic()+.5
        while time.monotonic()<end:
            actual=self.geometry(wid)
            if actual==rect: return actual
            time.sleep(.02)
        return self.geometry(wid)
    def apply(self, wid,pid,m,offsets):
        self.verify(wid,pid)
        if self.monitor()!=m: raise RuntimeError('Output changed during adjustment')
        r=target(m,offsets)
        if list(offsets)==[0,0,0,0]:
            self.message(wid,'_NET_WM_STATE',[1,self.atom('_NET_WM_STATE_FULLSCREEN'),0,2])
            end=time.monotonic()+1
            while time.monotonic()<end:
                if self.geometry(wid)==r and self.atom('_NET_WM_STATE_FULLSCREEN') in self.states(wid): return r
                time.sleep(.02)
            raise RuntimeError('Default fullscreen geometry not verified')
        self.unmaximize(wid); self.verify(wid,pid)
        # Openbox's keepBorder leaves one pixel even on undecorated windows.
        # Remove it on this verified client so one full-size axis is exact.
        self.borderless(wid, pid)
        actual=self.move(wid,r)
        if actual!=r: raise RuntimeError(f'WM constrained requested {r} to {actual}')
        extents=self.prop(wid,'_NET_FRAME_EXTENTS')
        if extents != [0,0,0,0]: raise RuntimeError(f'Unexpected frame extents: {extents}')
        return actual
    def snapshot(self,wid): return self.geometry(wid),self.states(wid),self.motif(wid)
    def restore(self,wid,pid,snapshot):
        self.verify(wid,pid); rect,states,motif=snapshot
        if motif: self.property32(wid, '_MOTIF_WM_HINTS', '_MOTIF_WM_HINTS', motif)
        else:
            self.delete_prop(self.d, wid, self.atom('_MOTIF_WM_HINTS')); self.sync(self.d, 0)
        self.unmaximize(wid); self.move(wid,rect)
        above=self.atom('_NET_WM_STATE_ABOVE')
        self.message(wid,'_NET_WM_STATE',[1 if above in states else 0,above,0,2])
        for a in ('_NET_WM_STATE_MAXIMIZED_VERT','_NET_WM_STATE_MAXIMIZED_HORZ','_NET_WM_STATE_FULLSCREEN'):
            atom=self.atom(a)
            if atom in states: self.message(wid,'_NET_WM_STATE',[1,atom,0,2])
        end=time.monotonic()+1
        while time.monotonic()<end:
            if self.geometry(wid)==rect and self.states(wid)==states and self.motif(wid)==motif: return
            time.sleep(.02)
        raise RuntimeError('Original window state not verified')
    def wait_new(self,before,pid,proc,timeout=5):
        end=time.monotonic()+timeout
        while time.monotonic()<end and proc.poll() is None:
            hits=[wid for wid,p in self.pc_windows().items() if wid not in before and p==pid]
            if len(hits)==1:
                # Wait for the initial Openbox fullscreen rule, not just client mapping.
                wid=hits[0]
                if self.atom('_NET_WM_STATE_FULLSCREEN') in self.states(wid) and self.geometry(wid)==self.monitor().rect:
                    return wid
            if len(hits)>1: raise RuntimeError('Ambiguous PCManFM windows')
            time.sleep(.05)
        raise RuntimeError('No unique new PCManFM window owned by launched process')
