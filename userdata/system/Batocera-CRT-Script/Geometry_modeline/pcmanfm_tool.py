#!/usr/bin/env python3
"""PCManFM-only live centering with ES-style controls and an isolated X11 worker."""
import argparse
import json
import os
from pathlib import Path
import select
import shutil
import signal
import subprocess
import sys
import time

from pcmanfm_backend import X11, Rect, Monitor, crt_guard, read_config, select_profile, log, target, runtime_lock, nudge
from pcmanfm_worker import start_pcmanfm

HERE = Path(__file__).resolve().parent
LIVE_CONTROLS = (
    'Arrows: 1  LB/RB: 10  X/Y or R: reset all',
    'A / Enter: review  B / Esc: cancel',
)
GAMEPAD_HELP = (
    ('D-PAD/STICK', 'Choose / +/-1 px'),
    ('LB / RB', '-10 / +10 pixels'),
    ('A (bottom)', 'Review / select'),
    ('B (right)', 'Back / discard'),
    ('X / Y', 'Reset preview'),
    ('BACK+START', 'Exit without save'),
)
KEYBOARD_HELP = (
    ('UP / DOWN', 'Select a field'),
    ('LEFT / RIGHT', 'Adjust 1 pixel'),
    ('PAGE DOWN / PAGE UP', 'Adjust -10 / +10 pixels'),
    ('R', 'Reset preview to fullscreen'),
    ('ENTER / RETURN', 'Review / choose'),
    ('ESCAPE', 'Back / discard preview'),
    ('CTRL + Q', 'Exit the tool without saving'),
)


def wrap_text(text, font, width):
    lines, line = [], ''
    for word in str(text).split():
        candidate = (line+' '+word).strip()
        if font.size(candidate)[0] <= width:
            line = candidate
            continue
        if line: lines.append(line)
        line = ''
        for char in word:
            if line and font.size(line+char)[0] > width:
                lines.append(line); line = ''
            line += char
    if line: lines.append(line)
    return lines


def user_error(error):
    text = str(error)
    if 'WM constrained' in text or 'frame extents' in text:
        return 'Openbox refused that size. Try a smaller adjustment.'
    if 'inside output' in text or 'Invalid offsets' in text:
        return 'Position/size limit. Shrink the size before moving.'
    if 'Display changed' in text or 'Output changed' in text:
        return 'Display changed. Close and reopen the tool.'
    if len(text) > 100: return 'Adjustment failed. See pcmanfm_tool.log for details.'
    return text


def launch():
    """Unsupported adjustment still runs the stock file manager exactly once."""
    proc = None
    try:
        crt_guard()
        with runtime_lock(), X11() as x:
            m = x.monitor()
            crt_guard(m)
            profile_key, values = select_profile(read_config(), m)
            log(f'F1 profile lookup: current={m.key}; matched={profile_key}')
            if not values or values == [0, 0, 0, 0]: raise RuntimeError('No adjusted profile for this mode')
            target(m, values)
            before = x.pc_windows()
            if before: raise RuntimeError('Existing PCManFM windows; using stock launch')
            proc = start_pcmanfm()
            try:
                wid = x.wait_new(before, proc.pid, proc)
                snapshot = x.snapshot(wid)
                try: applied = x.apply(wid, proc.pid, m, values)
                except Exception:
                    x.restore(wid, proc.pid, snapshot)
                    raise
                log(f'F1 applied: {m.key} {values}; profile={profile_key}; geometry={applied}')
            except Exception as exc: log(f'F1 adjustment skipped: {exc}')
            return proc.wait()
    except Exception as exc:
        log(f'F1 stock fallback: {exc}')
        if proc is not None: return proc.wait()
        return start_pcmanfm().wait()


class Worker:
    def __init__(self):
        self.proc = subprocess.Popen([sys.executable, '-B', str(HERE / 'pcmanfm_worker.py')],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)

    def call(self, command, **args):
        self.proc.stdin.write(json.dumps({'command': command, **args}) + '\n')
        self.proc.stdin.flush()
        if not select.select([self.proc.stdout], [], [], 12)[0]:
            raise RuntimeError('Window manager did not respond in time')
        line = self.proc.stdout.readline(65537)
        if not line or len(line) > 65536: raise RuntimeError('X11 worker disconnected')
        try: result = json.loads(line)
        except ValueError: raise RuntimeError('Unexpected X11 worker output: ' + repr(line[:160])) from None
        if not result.get('ok'): raise RuntimeError(result.get('error', 'X11 request failed'))
        return result['value']

    def close(self):
        # EOF restores/closes only this worker's verified preview.
        try: self.proc.stdin.close()
        except OSError: pass
        try: self.proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            log('X11 worker stuck; terminating worker, leaving unidentified windows untouched')
            self.proc.terminate()
            try: self.proc.wait(timeout=3)
            except subprocess.TimeoutExpired: self.proc.kill(); self.proc.wait()
        self.proc.stdout.close()


class UI:
    GREEN, DIM, YELLOW, BG = (0, 255, 100), (0, 160, 65), (255, 230, 0), (3, 12, 5)

    def __init__(self, pg):
        self.pg, self.worker = pg, None
        # The panel is a utility window. Avoid the normal-app fullscreen rule
        # rather than repeatedly undoing SDL's window state after mapping.
        os.environ['SDL_X11_WINDOW_TYPE'] = '_NET_WM_WINDOW_TYPE_UTILITY'
        pg.display.init(); pg.font.init(); pg.key.set_repeat(0)
        display = pg.display.Info()
        self.native_size = (display.current_w, display.current_h)
        self.repeat_key, self.repeat_at = None, 0
        self.mode(False)

    def mode(self, compact):
        pg = self.pg
        self.compact = compact
        self.logical = (460, 252) if compact else (640, 480)
        if compact:
            scale = min(1, (self.info['width']-24)/460, (self.info['height']-24)/252)
            size = tuple(round(n*scale) for n in self.logical)
            position = ((self.info['width']-size[0])//2, (self.info['height']-size[1])//2)
        else:
            size = self.native_size
            position = (0, 0)
        os.environ['SDL_VIDEO_WINDOW_POS'] = f'{position[0]},{position[1]}'
        self.screen = pg.display.set_mode(size, pg.NOFRAME)
        # Remain windowed even for a screen-sized menu. The isolated helper
        # positions only our verified window, including worker-error recovery.
        pg.display.set_caption('CRT PCManFM Centering & Scaling')
        pg.mouse.set_visible(False)
        self.canvas = pg.Surface(self.logical)
        self.font = pg.font.SysFont('DejaVu Sans Mono,monospace', 16 if compact else 21, bold=True)
        self.small = pg.font.SysFont('DejaVu Sans Mono,monospace', 13 if compact else 16)
        self.draw('PCMANFM CENTERING & SCALING', ['Please wait...'])
        if self.worker is not None and self.worker.proc.poll() is None:
            self.worker.call('ui', window=pg.display.get_wm_info()['window'],
                             width=self.screen.get_width(), height=self.screen.get_height(), compact=compact)
        else:
            result = subprocess.run([sys.executable, '-B', str(HERE/'pcmanfm_worker.py'),
                '--place-ui', str(pg.display.get_wm_info()['window']), str(size[0]), str(size[1]),
                str(position[0]), str(position[1])], capture_output=True, text=True, timeout=8)
            if result.returncode: raise RuntimeError('Could not place tool menu: '+result.stdout[-300:])
        pg.event.clear()
        self.repeat_key = None

    def text(self, text, y, color=None, small=False):
        pg = self.pg
        surface = (self.small if small else self.font).render(text, True, color or self.GREEN)
        width = self.logical[0]-28
        if surface.get_width() > width:
            surface = pg.transform.smoothscale(surface, (width, surface.get_height()))
        self.canvas.blit(surface, (14, y))

    def draw(self, title, rows, selected=None, footer='', status=''):
        pg = self.pg
        w, h = self.logical
        self.canvas.fill(self.BG)
        pg.draw.rect(self.canvas, self.GREEN, (4, 4, w-8, h-8), 2)
        self.text(title, 13)
        top, step = (45, 24) if self.compact else (83, 42)
        for i, row in enumerate(rows):
            self.text(('> ' if i == selected else '  ')+row, top+i*step,
                      self.YELLOW if i == selected else self.GREEN)
        footer_lines = footer.splitlines() if isinstance(footer, str) else list(footer)
        footer_top = h-28-17*(max(1, len(footer_lines))-1)
        if status:
            lines = wrap_text(status, self.small, w-28)
            for i, line in enumerate(lines[:2]):
                self.text(line, footer_top-41+i*17, self.YELLOW, small=True)
        for i, line in enumerate(footer_lines):
            self.text(line, footer_top+i*17, self.DIM, small=True)
        self.screen.blit(pg.transform.scale(self.canvas, self.screen.get_size()), (0, 0))
        pg.display.flip()

    def events(self):
        pg = self.pg
        repeatable = (pg.K_UP, pg.K_DOWN, pg.K_LEFT, pg.K_RIGHT, pg.K_PAGEUP, pg.K_PAGEDOWN)
        for event in pg.event.get():
            if event.type == pg.QUIT: raise InterruptedError('Exit requested')
            if event.type == pg.KEYUP and event.key == self.repeat_key: self.repeat_key = None
            if event.type == pg.KEYDOWN:
                if event.key == pg.K_q and event.mod & pg.KMOD_CTRL:
                    raise InterruptedError('Hotkey exit; unsaved changes discarded')
                if event.key in repeatable:
                    self.repeat_key, self.repeat_at = event.key, time.monotonic()+.28
                yield event.key
        if self.repeat_key is not None and time.monotonic() >= self.repeat_at:
            if pg.key.get_pressed()[self.repeat_key]:
                self.repeat_at = time.monotonic()+.08
                yield self.repeat_key
            else: self.repeat_key = None

    def choose(self, title, rows, status='', initial=0):
        pg, choice = self.pg, initial
        clock = pg.time.Clock()
        while True:
            self.draw(title, rows, choice, 'A / Enter: choose    B / Esc: back', status)
            for key in self.events():
                if key == pg.K_ESCAPE: return None
                if key in (pg.K_UP, pg.K_LEFT): choice = (choice-1) % len(rows)
                elif key in (pg.K_DOWN, pg.K_RIGHT): choice = (choice+1) % len(rows)
                elif key in (pg.K_RETURN, pg.K_KP_ENTER): return choice
            clock.tick(60)

    def draw_help(self, page, selected=0):
        # Share only the existing drawing helper. Importing it here keeps the
        # native F1 launch path independent of the help renderer.
        from geometry import draw_xbox360
        pg = self.pg
        width, height = self.screen.get_size()
        scale = min(width / 640, height / 480)
        canvas = pg.Surface((640, 480))
        green, dim, yellow = (0, 255, 102), (65, 177, 107), (255, 230, 0)
        canvas.fill((5, 15, 5))
        pg.draw.rect(canvas, (0, 0, 0), (18, 18, 604, 444))
        pg.draw.rect(canvas, green, (18, 18, 604, 444), 2)
        if not hasattr(self, 'help_fonts'):
            self.help_fonts = {}

        def text(value, x, y, size=16, color=green, center=False):
            if size not in self.help_fonts:
                self.help_fonts[size] = pg.font.SysFont('monospace', size, bold=True)
            label = self.help_fonts[size].render(value, True, color)
            canvas.blit(label, label.get_rect(midtop=(x, y)) if center else (x, y))

        text('HELP - BUTTON MAPPING', 320, 34, 22, center=True)
        text('XBOX 360 POSITIONS' if page == 'gamepad' else 'KEYBOARD CONTROLS',
             320, 65, 15, yellow, True)
        if page == 'gamepad':
            if not hasattr(self, 'help_pad'):
                self.help_pad = pg.Surface((238, 180), pg.SRCALPHA)
                draw_xbox360(pg, self.help_pad, pg.Rect(0, 0, 238, 180))
            canvas.blit(self.help_pad, (30, 106))
            for index, (control, action) in enumerate(GAMEPAD_HELP):
                text(control, 282, 106 + index * 30, 14, yellow)
                text(action, 397, 106 + index * 30, 14)
            text('START alone: unused', 150, 292, 12, dim, True)
            notes = ('Up/Down selects. Left/Right adjusts one pixel.',
                     'Reset affects the preview until Apply and save.')
            choices = ('Keyboard controls', 'Back to PCManFM Tool')
        else:
            for index, (control, action) in enumerate(KEYBOARD_HELP):
                y = 88 + index * 31
                text(control, 36, y, 14, yellow)
                text(action, 36, y + 16, 12)
            notes = ('Changes are saved only after Apply and save.',
                     'Escape goes back; Ctrl+Q exits the tool.')
            choices = ('Back to gamepad controls', 'Back to PCManFM Tool')
        for index, line in enumerate(notes):
            text(line, 320, 319 + index * 17, 13, dim, True)
        for index, choice in enumerate(choices):
            rect = pg.Rect(36, 363 + index * 31, 568, 28)
            chosen = index == selected
            if chosen:
                pg.draw.rect(canvas, (0, 45, 18), rect, border_radius=4)
            text(('> ' if chosen else '  ') + choice, 45, rect.top + 5, 16,
                 green if chosen else dim)
        text('D-PAD: choose   A: select   B: back   BACK+START: exit',
             320, 433, 11, dim, True)
        size = (max(1, round(640 * scale)), max(1, round(480 * scale)))
        self.screen.fill((5, 15, 5))
        self.screen.blit(pg.transform.smoothscale(canvas, size),
                         ((width - size[0]) // 2, (height - size[1]) // 2))
        pg.display.flip()

    def help(self):
        pg = self.pg
        page, selected = 'gamepad', 0
        clock = pg.time.Clock()
        while True:
            self.draw_help(page, selected)
            for key in self.events():
                if key == pg.K_ESCAPE:
                    if page == 'gamepad': return
                    page, selected = 'gamepad', 0
                elif key in (pg.K_UP, pg.K_DOWN, pg.K_LEFT, pg.K_RIGHT):
                    selected = 1 - selected
                elif key in (pg.K_RETURN, pg.K_KP_ENTER):
                    if selected == 1: return
                    page = 'keyboard' if page == 'gamepad' else 'gamepad'
                    selected = 0
            clock.tick(60)

    def calibrate(self):
        pg = self.pg
        self.draw('STARTING LIVE PREVIEW', ['Please wait...'])
        try:
            self.info = self.worker.call('begin')
            self.mode(True)
            values = self.info['offsets'][:]
            monitor = Monitor(self.info['output'], Rect(0, 0, self.info['width'], self.info['height']))
            labels = ['Horizontal position', 'Vertical position', 'Horizontal size', 'Vertical size']
            selected, status, last_check = 2, 'Shrink size first; then adjust position.', 0
            clock = pg.time.Clock()
            while True:
                if time.monotonic()-last_check > 1:
                    self.worker.call('check'); last_check = time.monotonic()
                self.draw('LIVE PCMANFM PREVIEW', [f'{n}: {v:+d}' for n, v in zip(labels, values)],
                          selected, LIVE_CONTROLS, status)
                for key in self.events():
                    if key == pg.K_ESCAPE: return False
                    if key == pg.K_UP: selected = (selected-1) % 4
                    elif key == pg.K_DOWN: selected = (selected+1) % 4
                    elif key in (pg.K_RETURN, pg.K_KP_ENTER):
                        answer = self.choose('APPLY AND SAVE?', ['Discard changes', 'Apply and save', 'Back to calibration'])
                        if answer == 0: return False
                        if answer == 1:
                            self.draw('SAVING PROFILE', ['Please wait...'])
                            self.worker.call('save')
                            return True
                    else:
                        candidate = values[:]
                        steps = {pg.K_LEFT:-1, pg.K_RIGHT:1, pg.K_PAGEDOWN:-10, pg.K_PAGEUP:10}
                        hint = ''
                        if key in steps: candidate, hint = nudge(monitor, values, selected, steps[key])
                        elif key == pg.K_r: candidate = [0, 0, 0, 0]
                        else: continue
                        if candidate == values:
                            status = hint
                            continue
                        try:
                            result = self.worker.call('apply', values=candidate)
                            values, status = result['offsets'], hint
                        except RuntimeError as exc:
                            if 'Preview recovery failed' in str(exc): raise
                            status = user_error(exc)
                clock.tick(60)
        finally:
            self.draw('CLOSING LIVE PREVIEW', ['Please wait...'])
            self.worker.call('end')
            self.mode(False)

    def run(self):
        self.worker = Worker()
        try:
            self.info = self.worker.call('info')
            if self.info['width'] < 256 or self.info['height'] < 192:
                raise RuntimeError('Select a CRT mode of at least 256 x 192 pixels')
            self.worker.call('ui', window=self.pg.display.get_wm_info()['window'],
                             width=self.screen.get_width(), height=self.screen.get_height(), compact=False)
            while True:
                choice = self.choose('PCMANFM CENTERING & SCALING',
                                     ['Start calibration', 'Help - Button Mapping', 'Return to EmulationStation'],
                                     'Live F1 preview. Shrink size before moving.')
                if choice is None or choice == 2: return 0
                if choice == 1: self.help(); continue
                saved = self.calibrate()
                if not saved: return 0
                choice = self.choose('SETTINGS SAVED', ['Return to EmulationStation', 'Reboot now'],
                                     ('No reboot needed. F1 uses the profile while its hook is active.' if self.info['hook_installed']
                                      else 'Profile saved. F1 hook has not been enabled yet.'))
                return 10 if choice == 1 else 0
        finally: self.worker.close()


def reboot_from_ui(ui):
    """Only called for the user's explicit Reboot now choice after Save."""
    log('Reboot explicitly requested after saving')
    # UI.run has closed its worker. Keep SDL alive for progress and errors.
    ui.worker = None
    ui.draw('REBOOTING', ['Settings are saved.', 'Please wait...'])
    try:
        command = shutil.which('reboot')
        if command is None:
            raise RuntimeError('Native reboot command is unavailable')
        os.sync()
        result = subprocess.run([command], check=False, capture_output=True, text=True, timeout=15)
        if result.returncode:
            raise RuntimeError(f'Native reboot command exited {result.returncode}: {result.stderr[-300:]}')
    except (OSError, RuntimeError, subprocess.SubprocessError) as exc:
        log(f'Reboot request failed: {exc}')
        ui.mode(False)
        try:
            ui.choose('REBOOT FAILED', ['Return to EmulationStation'],
                      'Your settings are saved. Restart from EmulationStation when ready.')
        except (KeyboardInterrupt, InterruptedError) as cancelled:
            log(str(cancelled))
        return 1
    log('Reboot request accepted')
    return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--launch', action='store_true')
    parser.add_argument('--probe', action='store_true')
    args = parser.parse_args()
    if args.launch: return launch()
    if args.probe:
        crt_guard()
        with X11() as x:
            m = x.monitor(); crt_guard(m)
            print(json.dumps({'key':m.key, 'mode':m.mode, 'pcmanfm_windows':x.pc_windows(),
                              'workarea':x.prop(x.root, '_NET_WORKAREA')}))
        return 0
    os.environ['SDL_VIDEODRIVER'] = 'x11'
    os.environ['PYGAME_HIDE_SUPPORT_PROMPT'] = '1'
    # pygame imports numpy only for the optional surfarray module and catches only ImportError.
    # NumPy raises RuntimeError on a CPU without its baseline (X86_V2, for example Core 2), so block it.
    try:
        import numpy  # noqa: F401
    except Exception:
        sys.modules['numpy'] = None
    import pygame
    ui, code = None, 1
    try:
        ui = UI(pygame)
        code = ui.run()
        if code == 10:
            code = reboot_from_ui(ui)
    except (KeyboardInterrupt, InterruptedError) as exc:
        log(str(exc)); code = 0
    except Exception as exc:
        log(f'Editor error: {exc}')
        if ui is not None:
            # Failed worker must not be consulted while displaying the error.
            ui.worker = None
            ui.mode(False)
            ui.choose('UNABLE TO CONTINUE', ['Return to EmulationStation'], str(exc))
    finally: pygame.quit()
    return code


if __name__ == '__main__':
    def stop(signum, frame): raise KeyboardInterrupt()
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGHUP, stop)
    sys.exit(main())
