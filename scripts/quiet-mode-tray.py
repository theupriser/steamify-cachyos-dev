#!/usr/bin/env python3
"""Taskbar (system tray) icon for quiet mode on the Steam Machine's KDE desktop: shows on/off and switches it.

It only calls quiet-mode.sh (next to this file); the state is whether that script's state file exists.
  quiet-mode-tray.py              run the tray icon
  quiet-mode-tray.py --install    start it at every desktop login (an autostart entry)
  quiet-mode-tray.py --uninstall
Needs PySide6. Env: QUIET_MODE_SCRIPT, QUIET_STATE.
"""
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = Path(os.environ.get('QUIET_MODE_SCRIPT', HERE / 'quiet-mode.sh'))
STATE = Path(os.environ.get('QUIET_STATE', Path.home() / '.local/state/steamify-quiet-mode'))
AUTOSTART = Path.home() / '.config/autostart/steamify-quiet-mode-tray.desktop'

if '--install' in sys.argv:
    AUTOSTART.parent.mkdir(parents=True, exist_ok=True)
    AUTOSTART.write_text('[Desktop Entry]\nType=Application\nName=Quiet mode\n'
                         f'Exec=/usr/bin/python3 "{Path(__file__).resolve()}"\nX-KDE-autostart-after=panel\n')
    print(f'installed: {AUTOSTART}')
    sys.exit(0)
if '--uninstall' in sys.argv:
    AUTOSTART.unlink(missing_ok=True)
    print('removed')
    sys.exit(0)

from PySide6.QtCore import QLockFile, QProcess, QRectF, Qt, QTimer
from PySide6.QtGui import QAction, QColor, QFont, QIcon, QPainter, QPixmap
from PySide6.QtWidgets import QApplication, QMenu, QMessageBox, QSystemTrayIcon


def icon(on):
    """A filled orange badge with a Q when on, a grey ring when off: readable without hovering."""
    pm = QPixmap(64, 64)
    pm.fill(Qt.transparent)
    p = QPainter(pm)
    p.setRenderHint(QPainter.Antialiasing)
    grey, orange = QColor('#9aa0a6'), QColor('#f67400')
    if on:
        p.setBrush(orange)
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
    p.drawText(pm.rect(), Qt.AlignCenter, 'Q')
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
        self.toggle = QAction()
        self.toggle.triggered.connect(self.switch)
        quit_action = QAction('Close this icon', self.menu)
        quit_action.triggered.connect(app.quit)
        for a in (self.header, self.toggle):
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
        on = STATE.exists()
        busy = self.proc is not None
        text = 'Quiet mode: on' if on else 'Quiet mode: off'
        self.tray.setIcon(icon(on))
        self.tray.setToolTip(text + (' (switching...)' if busy else ''))
        self.header.setText(text)
        self.toggle.setText('Turn quiet mode off' if on else 'Turn quiet mode on')
        self.toggle.setEnabled(not busy)

    def switch(self):
        want = 'off' if STATE.exists() else 'on'
        if want == 'off' and QMessageBox.question(
                None, 'Quiet mode', 'Turn quiet mode off?\n\nHDMI-CEC and the speakers come back, which may wake the TV.'
        ) != QMessageBox.Yes:
            return
        self.proc = QProcess()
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
