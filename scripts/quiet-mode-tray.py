#!/usr/bin/env python3
"""Taskbar (system tray) icon for quiet mode on the Steam Machine's KDE desktop: shows on/off and switches it.

It only calls quiet-mode.sh (next to this file); the mode comes from that script's state files.
  quiet-mode-tray.py              run the tray icon
  quiet-mode-tray.py video|all|off|status   the same switch on the command line
  quiet-mode-tray.py --install    start it at every desktop login (an autostart entry)
  quiet-mode-tray.py --uninstall
Needs PySide6. Env: QUIET_MODE_SCRIPT, QUIET_STATE.
"""
import os
import subprocess
import sys
from pathlib import Path

FROZEN = getattr(sys, 'frozen', False)   # built into a binary: quiet-mode.sh is packed inside it
HERE = Path(sys._MEIPASS) if FROZEN else Path(__file__).resolve().parent
SCRIPT = Path(os.environ.get('QUIET_MODE_SCRIPT', HERE / 'quiet-mode.sh'))
STATE = Path(os.environ.get('QUIET_STATE', Path.home() / '.config/quietmode/state'))
AUTOSTART = Path.home() / '.config/autostart/steamify-quiet-mode-tray.desktop'



def host_env():
    """The environment for child processes: without the binary's own libraries."""
    env = dict(os.environ)
    if FROZEN:
        original = env.pop('LD_LIBRARY_PATH_ORIG', None)
        env.pop('LD_LIBRARY_PATH', None)
        if original:
            env['LD_LIBRARY_PATH'] = original
    return env


if len(sys.argv) > 1 and sys.argv[1] in ('video', 'all', 'off', 'status'):   # the command line, without the icon
    sys.exit(subprocess.run(['/bin/bash', str(SCRIPT), sys.argv[1]], env=host_env()).returncode)
if '--install' in sys.argv:
    AUTOSTART.parent.mkdir(parents=True, exist_ok=True)
    command = f'"{sys.executable}"' if FROZEN else f'/usr/bin/python3 "{Path(__file__).resolve()}"'
    AUTOSTART.write_text('[Desktop Entry]\nType=Application\nName=Quiet mode\n'
                         f'Exec={command}\nX-KDE-autostart-after=panel\n')
    print(f'installed: {AUTOSTART}')
    sys.exit(0)
if '--uninstall' in sys.argv:
    AUTOSTART.unlink(missing_ok=True)
    print('removed')
    sys.exit(0)

from PySide6.QtCore import QLockFile, QProcess, QProcessEnvironment, QRectF, Qt, QTimer
from PySide6.QtGui import QAction, QActionGroup, QColor, QFont, QIcon, QPainter, QPixmap
from PySide6.QtWidgets import QApplication, QMenu, QMessageBox, QSystemTrayIcon


NAMES = {'off': 'Not quiet', 'video': 'Video quiet', 'all': 'Video and sound quiet'}


def mode_now():
    if not STATE.exists():
        return 'off'
    try:
        return Path(f'{STATE}.mode').read_text().strip() or 'all'
    except OSError:
        return 'all'


def icon(mode):
    """Grey ring: not quiet. Blue "V": video quiet. Orange "Q": video and sound quiet."""
    on = mode != 'off'
    pm = QPixmap(64, 64)
    pm.fill(Qt.transparent)
    p = QPainter(pm)
    p.setRenderHint(QPainter.Antialiasing)
    grey, orange = QColor('#9aa0a6'), QColor('#f67400')
    if on:
        p.setBrush(orange if mode == 'all' else QColor('#1d99f3'))
        p.setPen(Qt.NoPen)
        p.drawEllipse(QRectF(4, 4, 56, 56))
    else:
        pen = p.pen()
        pen.setColor(grey)
        pen.setWidth(5)
        p.setPen(pen)
        p.drawEllipse(QRectF(6, 6, 52, 52))
    font = QFont()
    font.setPixelSize(36)
    font.setBold(True)
    p.setFont(font)
    p.setPen(QColor('white') if on else grey)
    p.drawText(pm.rect(), Qt.AlignCenter, 'V' if mode == 'video' else 'Q')
    p.end()
    return QIcon(pm)


class Tray:
    def __init__(self, app):
        self.app = app
        self.proc = None
        self.tray = QSystemTrayIcon()
        self.menu = QMenu()
        self.header = QAction()
        self.header.setEnabled(False)
        self.group = QActionGroup(self.menu)   # one of the three is ticked
        self.modes = {}
        for mode, name in NAMES.items():
            a = QAction(name, self.group)
            a.setCheckable(True)
            a.triggered.connect(lambda _checked=False, m=mode: self.switch(m))
            self.modes[mode] = a
        quit_action = QAction('Close this icon', self.menu)
        quit_action.triggered.connect(app.quit)
        self.menu.addAction(self.header)
        for a in self.modes.values():
            self.menu.addAction(a)
        self.menu.addSeparator()
        self.menu.addAction(quit_action)
        self.tray.setContextMenu(self.menu)
        self.tray.activated.connect(lambda reason: reason == QSystemTrayIcon.Trigger and self.menu.popup(self.tray.geometry().center()))
        self.timer = QTimer()
        self.timer.timeout.connect(self.refresh)   # also follows changes made over ssh
        self.timer.start(3000)
        self.refresh()
        self.tray.show()

    def refresh(self):
        mode = mode_now()
        busy = self.proc is not None
        text = 'Quiet mode: ' + NAMES[mode].lower()
        self.tray.setIcon(icon(mode))
        self.tray.setToolTip(text + (' (switching...)' if busy else ''))
        self.header.setText(text)
        for m, a in self.modes.items():
            a.setChecked(m == mode)
            a.setEnabled(not busy)

    def switch(self, want):
        if want == mode_now():
            return self.refresh()
        if want == 'off' and QMessageBox.question(
                None, 'Quiet mode', 'Turn quiet mode off?\n\nHDMI-CEC and the speakers come back, which may wake the TV.'
        ) != QMessageBox.Yes:
            return self.refresh()
        self.proc = QProcess()
        env = QProcessEnvironment()
        for key, value in host_env().items():
            env.insert(key, value)
        self.proc.setProcessEnvironment(env)
        self.proc.setProcessChannelMode(QProcess.MergedChannels)
        self.proc.finished.connect(self.done)
        self.proc.start('/bin/bash', [str(SCRIPT), want])
        self.refresh()

    def done(self, code, _status):
        output = bytes(self.proc.readAll()).decode(errors='replace').strip()
        self.proc = None
        self.refresh()
        if code != 0:
            self.tray.showMessage('Quiet mode failed', output[-300:], QSystemTrayIcon.Warning)


def main():
    app = QApplication(sys.argv)
    app.setQuitOnLastWindowClosed(False)
    app.setApplicationName('Quiet mode')
    lock = QLockFile(os.path.join(os.environ.get('XDG_RUNTIME_DIR', '/tmp'), 'steamify-quiet-mode-tray.lock'))
    if not lock.tryLock(100):
        return 0   # already running
    tray = Tray(app)
    return app.exec()


if __name__ == '__main__':
    sys.exit(main())
