#!/usr/bin/env python3
"""Install-Linux-GUI.py - graphical front-end for Install-Linux.sh.

The terminal installer stays the engine: this script only asks the questions in
a wizard and then runs the real ./Install-Linux.sh, answering its prompts the
way you chose (through the WC_ANSWER_<KEY> variables it understands, see
`./Install-Linux.sh --help`). The script runs inside a pseudo-terminal, so
anything it asks that was not anticipated (a sudo password, a surprise prompt)
shows up as a dialog instead of hanging.

If PyQt6 is missing it is installed first, with the same PkgManager.sh the
installer itself uses, and this script restarts.

    python3 Install-Linux-GUI.py                 # open the wizard
    python3 Install-Linux-GUI.py --bootstrap-only  # just make sure PyQt6 is installed
    python3 Install-Linux-GUI.py --update-scripts  # start with that action already chosen

The same flags Install-Linux.sh takes (--install, --update-scripts,
--update-wallpapers, --thumbnails, --zen-hotreload) preselect the matching card
so another installer can hand over its intent without changing what you decide.
"""
import codecs
import fcntl
import html
import os
import pty
import re
import shutil
import signal
import struct
import subprocess
import sys
import termios
from pathlib import Path

REPO = Path(__file__).resolve().parent
SUPPORT = REPO / "scripts-linux" / "installSupportScripts"
INSTALLER = REPO / "Install-Linux.sh"


# --------------------------------------------------------------------------- #
# Bootstrap: PyQt6 first, using the installer's own package manager layer.
# --------------------------------------------------------------------------- #
def _notify(message: str, error: bool = True):
    """Best effort to reach a user who launched this without a terminal (file manager, launcher)."""
    print(message, file=sys.stderr if error else sys.stdout)
    for cmd in (["notify-send", "WallpaperChanger installer", message],
                ["kdialog", "--error" if error else "--msgbox", message],
                ["zenity", "--error" if error else "--info", "--text", message]):
        if shutil.which(cmd[0]) and (os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY")):
            subprocess.call(cmd, stderr=subprocess.DEVNULL)
            return


# Same PkgManager.sh the installer uses: sync the repos, install the distro's PyQt6 package.
_PKG_STEP = 'source "$1/PkgManager.sh" || exit 1; sync_repos; install_pkgs python-pyqt6'


def _install_pyqt6() -> int:
    """Returns 0 on success. Asks for privileges without needing a terminal when it can."""
    graphical = bool(os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY"))
    # 1) polkit: the desktop's own password dialog. The package step then runs as root, so the
    #    sudo calls inside PkgManager.sh become plain calls (and cannot prompt a second time).
    if graphical and shutil.which("pkexec"):
        rc = subprocess.call(["pkexec", "bash", "-c", 'sudo() { "$@"; }; ' + _PKG_STEP, "bash", str(SUPPORT)], cwd=REPO)
        if rc == 126:                      # dialog dismissed or not authorised: respect that
            _notify("Authentication was cancelled, so PyQt6 was not installed.")
            return 126
        if rc != 127:                      # 127 = no polkit agent could ask; anything else is the real result
            return rc
        print("No polkit authentication agent is running; trying the terminal instead.")
    # 2) plain sudo, prompting on the terminal
    if sys.stdin.isatty():
        return subprocess.call(["bash", "-c", _PKG_STEP, "bash", str(SUPPORT)], cwd=REPO)
    _notify("PyQt6 has to be installed first, which needs administrator rights, and neither a polkit "
            "authentication dialog nor a terminal is available. Start this from a terminal instead.")
    return 127


def ensure_pyqt6():
    try:
        import PyQt6.QtWidgets  # noqa: F401
        return
    except ImportError:
        pass

    print("PyQt6 is not installed. Installing it first (the wallpaper picker needs it too)...")
    rc = _install_pyqt6()
    if rc in (126, 127):
        sys.exit(1)
    if rc != 0:
        _notify("Could not install PyQt6. Install your distribution's PyQt6 package and run this again.")
        sys.exit(1)

    # Restart so the freshly installed system package is picked up (also tries the
    # system python in case this one runs from a virtualenv).
    for py in (sys.executable, "/usr/bin/python3"):
        if py and os.path.exists(py) and subprocess.call(
                [py, "-c", "import PyQt6.QtWidgets"], stderr=subprocess.DEVNULL) == 0:
            os.execv(py, [py] + sys.argv)
    _notify("PyQt6 is still not importable after the package step. If the package manager reported an error, "
            "install your distribution's PyQt6 package yourself; if you use a virtualenv, run: /usr/bin/python3 " + sys.argv[0])
    sys.exit(1)


if __name__ == "__main__":
    if not INSTALLER.exists():
        sys.exit(f"Install-Linux.sh not found next to this script ({REPO}).")
    ensure_pyqt6()
    if "--bootstrap-only" in sys.argv:
        print("PyQt6 is installed.")
        sys.exit(0)

from PyQt6.QtCore import (QEventLoop, QObject, QPointF, QProcess, QProcessEnvironment, QRectF, QSize,
                          QSocketNotifier, Qt, QTimer, pyqtProperty, pyqtSignal)
from PyQt6.QtGui import QFontDatabase, QPainter, QPalette
from PyQt6.QtWidgets import (QAbstractButton, QApplication, QButtonGroup, QCheckBox, QComboBox, QFileDialog,
                             QFrame, QGridLayout, QGroupBox, QHBoxLayout, QInputDialog, QLabel, QLineEdit, QMessageBox,
                             QPlainTextEdit, QProgressBar, QProgressDialog, QPushButton, QRadioButton, QTextBrowser,
                             QVBoxLayout, QWidget, QWizard, QWizardPage, QSizePolicy, QScrollArea, QToolButton)

HOME = Path.home()
CONFIG_DIR = HOME / ".config" / "WallpaperChanger"
PICTURES = HOME / "Pictures"
WALLS_DIR = PICTURES / "wallpapers"
REPO_WALLS = REPO / "wallpapers"
DEFAULT_WALLS = REPO / "wallpapersDefaultInstall" / "linux"

RULES = (
    "The wallpapers folder must look like this:\n\n"
    "  wallpapers/sfw/16-9/...     (any aspect ratios you like)\n"
    "  wallpapers/nsfw/16-9/...    (optional; same ratios as sfw)\n\n"
    "Every wallpaper needs a variant with the same file name in each ratio folder, files in nsfw/ must be\n"
    "named nsfw-<name>, and the formats must be jpg, jpeg, png, pnm, tga, tiff, webp, bmp, farbfeld or gif."
)

# Reuses the terminal installer's own functions: structure validation, ratio listing, and the
# display detection + closest-ratio matching (AspectRatioChecker.sh) behind the pre-ticked ratios.
QUERY = r'''
supportDir="$1"; src="$2"
source "$supportDir/WallpaperInstall.sh"
validate_wallpaper_structure "$src" || echo "INVALID=1"
detect_aspect_ratios "$src" ratios
printf 'RATIO=%s\n' "${ratios[@]}"
[ -d "$src/nsfw" ] && echo "NSFW=1"
tmp=$(mktemp); suggest_aspect_ratios "$src/sfw" sug > "$tmp"; sed 's/^/INFO=/' "$tmp"; rm -f "$tmp"
printf 'SUGGEST=%s\n' "${sug[@]}"
'''


def query_source(src: Path) -> dict:
    """Ask the terminal installer's helpers about a wallpapers source folder."""
    out = subprocess.run(["bash", "-c", QUERY, "bash", str(SUPPORT), str(src)], cwd=REPO,
                         capture_output=True, text=True).stdout
    info = {"invalid": False, "ratios": [], "nsfw": False, "suggested": [], "info": []}
    for line in out.splitlines():
        key, _, val = line.partition("=")
        if key == "INVALID":
            info["invalid"] = True
        elif key == "RATIO" and val:
            info["ratios"].append(val)
        elif key == "NSFW":
            info["nsfw"] = True
        elif key == "SUGGEST" and val:
            info["suggested"].append(val)
        elif key == "INFO" and val.strip():
            info["info"].append(val.rstrip())
    return info


# Same SeriesSelect.sh the terminal installer uses: distinct series across the chosen ratios
# (no duplicates when several ratios share a series), NSFW-only series only when NSFW is on.
SERIES_QUERY = r'''
source "$1/SeriesSelect.sh" || exit 1
root="$2"; nsfw="$3"; shift 3
list_series "$root" "$nsfw" "$@"
'''


def query_series(src: Path, ratios: list, with_nsfw: bool) -> list:
    """[(name, kind)] with kind sfw | nsfw (only in the NSFW folders) | both."""
    if not ratios:
        return []
    out = subprocess.run(["bash", "-c", SERIES_QUERY, "bash", str(SUPPORT), str(src), yn(with_nsfw), *ratios],
                         cwd=REPO, capture_output=True, text=True).stdout
    items = []
    for line in out.splitlines():
        name, _, kind = line.partition("\t")
        if name:
            items.append((name, kind or "sfw"))
    return items


CHARS_QUERY = r"""
source "$1/SeriesSelect.sh" || exit 1
root="$2"; nsfw="$3"; shift 3
list_series_characters "$root" "$nsfw" "$@"
"""


def query_characters(src: Path, ratios: list, with_nsfw: bool) -> dict:
    """{series: [character, ...]}, from the file names (the installer's own list_series_characters)."""
    if not ratios:
        return {}
    out = subprocess.run(["bash", "-c", CHARS_QUERY, "bash", str(SUPPORT), str(src), yn(with_nsfw), *ratios],
                         cwd=REPO, capture_output=True, text=True).stdout
    chars = {}
    for line in out.splitlines():
        serie, _, ch = line.partition("\t")
        if serie and ch:
            chars.setdefault(serie, []).append(ch)
    return {k: sorted(v, key=str.lower) for k, v in chars.items()}


def pretty_character(name: str) -> str:
    """firstCharacter -> 'first character' (display only; the real name is what gets sent)."""
    return re.sub(r"([a-z0-9])([A-Z])", r"\1 \2", name).lower()


ZWSP = "\u200b"


def wrappable(name: str, run: int = 14) -> str:
    """Display text for a series name: invisible break points after - _ . / and inside very long
    unbroken runs, so a long name wraps inside its tile instead of widening the column or being cut.
    (Only used for display; the real name is what gets selected and sent.)"""
    name = re.sub(r"([-_./+])", "\\1" + ZWSP, name)
    parts = []
    for chunk in name.split(ZWSP):
        for i in range(0, len(chunk), run):
            parts.append(chunk[i:i + run])
    return ZWSP.join(parts)


def qt_screen_fallback(src: Path, ratios: list) -> list:
    """When neither wayland-info nor xrandr reports displays, ask Qt and map through the same checker."""
    found = []
    for scr in QApplication.screens():
        size = scr.size() * scr.devicePixelRatio()
        res = f"{int(size.width())}x{int(size.height())}"
        out = subprocess.run(["bash", str(REPO / "scripts-linux" / "AspectRatioChecker.sh"), res, str(src / "sfw")],
                             capture_output=True, text=True).stdout.strip()
        name = Path(out).name if out else ""
        if name in ratios and name not in found:
            found.append(name)
    return found


def format_detected_line(line: str) -> str:
    """Rewrite ASCII arrows and resolution 'x' into cleaner typography."""
    cleaned = re.sub(r"\s*->\s*", "  →  ", line.strip())
    cleaned = re.sub(r"\b(\d+)\s*x\s*(\d+)\b", r"\1×\2", cleaned)
    return cleaned


# --------------------------------------------------------------------------- #
# Running Install-Linux.sh in a pseudo-terminal
# --------------------------------------------------------------------------- #
class Term:
    """Just enough of a terminal for installer output: strips ANSI, honours \\r and \\b."""
    ANSI = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[()][A-Z0-9]|\x1b[=>78]")

    def __init__(self):
        self.cur = ""
        self.overwrite = False
        self.pending = ""
        self.dec = codecs.getincrementaldecoder("utf-8")("replace")

    def feed(self, data: bytes) -> list:
        text = self.pending + self.dec.decode(data)
        self.pending = ""
        text = self.ANSI.sub("", text)
        esc = text.rfind("\x1b")            # an escape sequence cut in half by the read: wait for the rest
        if esc != -1:
            self.pending, text = text[esc:], text[:esc]
        lines = []
        for ch in text:
            if ch == "\r":
                self.overwrite = True
            elif ch == "\n":
                lines.append(self.cur)
                self.cur, self.overwrite = "", False
            elif ch == "\b":
                self.cur = self.cur[:-1]
            else:
                if self.overwrite:
                    self.cur, self.overwrite = "", False
                self.cur += ch
        return lines


PASSWORD_RE = re.compile(r"(?i)(pass(word|phrase)|\bpin\b)[^:]*:\s*$")
PROMPT_RE = re.compile(r"[\]?:>)]\s*$")
PROGRESS_RE = re.compile(r"(\d{1,3})%|[█░]|\[[=>#. -]{5,}\]")
YESNO_RE = re.compile(r"\[[yY]/[nN]\]|\[[nN]/[yY]\]")


class PtyRunner(QObject):
    output = pyqtSignal(list, str)   # newly finished lines, the unfinished live line
    prompt = pyqtSignal(str, str)    # kind ("password" | "yesno" | "text"), prompt text
    finished = pyqtSignal(int)

    def __init__(self, argv, env, cwd, parent=None):
        super().__init__(parent)
        self.argv, self.env, self.cwd = argv, env, cwd
        self.term = Term()
        self.proc = None
        self.master = -1
        self.waiting = False
        self.idle = QTimer(self, singleShot=True, interval=800)
        self.idle.timeout.connect(self._idle)
        self.poll = QTimer(self, interval=150)
        self.poll.timeout.connect(self._check_exit)

    def start(self):
        self.master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
        self.proc = subprocess.Popen(
            self.argv, stdin=slave, stdout=slave, stderr=slave, cwd=self.cwd, env=self.env,
            start_new_session=True, close_fds=True,
            preexec_fn=lambda: fcntl.ioctl(0, termios.TIOCSCTTY, 0))   # sudo & co want a controlling tty
        os.close(slave)
        os.set_blocking(self.master, False)
        self.notifier = QSocketNotifier(self.master, QSocketNotifier.Type.Read, self)
        self.notifier.activated.connect(self._readable)
        self.poll.start()

    # -- reading -------------------------------------------------------------
    def _drain(self) -> bool:
        got = False
        while True:
            try:
                data = os.read(self.master, 65536)
            except BlockingIOError:
                break
            except OSError:
                break
            if not data:
                break
            got = True
            self.waiting = False
            lines = self.term.feed(data)
            self.output.emit(lines, self.term.cur)
        return got

    def _readable(self):
        if self._drain():
            self.idle.start()

    def _check_exit(self):
        rc = self.proc.poll()
        if rc is None:
            return
        self.poll.stop()
        self.idle.stop()
        self._drain()
        self.notifier.setEnabled(False)
        if self.term.cur:
            self.output.emit([self.term.cur], "")
        os.close(self.master)
        self.finished.emit(rc)

    # -- prompts ---------------------------------------------------------------
    def _idle(self):
        live = self.term.cur
        if self.proc.poll() is not None or self.waiting or not live.strip():
            return
        if PASSWORD_RE.search(live):
            kind = "password"
        elif PROGRESS_RE.search(live):
            return                                   # a progress bar that is just quiet for a moment
        elif YESNO_RE.search(live):
            kind = "yesno"
        elif PROMPT_RE.search(live):
            kind = "text"
        else:
            return
        self.waiting = True
        self.prompt.emit(kind, live.strip())

    def reply(self, text: str, kind: str):
        self.waiting = False
        if kind == "yesno":
            # `read -n 1` takes one key and takes the terminal out of line mode while it waits; a plain
            # `read` stays in line mode and needs Enter. Ask the terminal which one is waiting.
            line_mode = bool(termios.tcgetattr(self.master)[3] & termios.ICANON)
            os.write(self.master, (text[:1] + ("\n" if line_mode else "")).encode())
        else:
            os.write(self.master, (text + "\n").encode())

    def cancel(self):
        if self.proc and self.proc.poll() is None:
            try:
                os.killpg(self.proc.pid, signal.SIGINT)
            except ProcessLookupError:
                return
            QTimer.singleShot(4000, self._kill)

    def _kill(self):
        if self.proc and self.proc.poll() is None:
            try:
                os.killpg(self.proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass


def yn(flag: bool) -> str:
    return "y" if flag else "n"


# --------------------------------------------------------------------------- #
# Wizard pages
# --------------------------------------------------------------------------- #
P_START, P_EXISTING, P_SOURCE, P_OPTIONS, P_SERIES, P_EXTRAS, P_SUMMARY, P_RUN = range(8)

ACTIONS = [
    ("install", "Install (or reinstall) WallpaperChanger", "Dependencies, scripts, wallpapers, themes.", None),
    ("update_scripts", "Update the installed scripts", "Copies only new and changed scripts.", "--update-scripts"),
    ("update_wallpapers", "Sync wallpapers from the repo", "Copies only new and updated wallpapers.", "--update-wallpapers"),
    ("thumbnails", "Install the thumbnail watcher", "Keeps the picker's thumbnails up to date automatically.", "--thumbnails"),
    ("zen", "Set up Zen Browser live theme reload", "Needs sudo and a download.", "--zen-hotreload"),
]

# A caller (for example the dotfiles installer) can name the action up front with
# the same flag the terminal installer takes. It only preselects the card: the
# wizard still shows the page, so nothing runs before you confirm.
ACTION_FLAGS = {(flag or "--install"): key for key, _t, _d, flag in ACTIONS}


def requested_action(argv):
    for arg in argv:
        if arg in ACTION_FLAGS:
            return ACTION_FLAGS[arg]
    return None


def label(text, wrap=True, bold=False, point_delta=0, align=None):
    lab = QLabel(text)
    lab.setWordWrap(wrap)
    f = lab.font()
    if bold:
        f.setBold(True)
    if point_delta:
        sz = f.pointSizeF()
        if sz > 0:
            f.setPointSizeF(sz + point_delta)
    if bold or point_delta:
        lab.setFont(f)
    if align is not None:
        lab.setAlignment(align)
    return lab


class SwitchToggle(QAbstractButton):
    """Pill switch using native palette colors."""

    def __init__(self, parent=None):
        super().__init__(parent)
        self.setCheckable(True)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self._thumb_pos = 0.0
        self.toggled.connect(self._on_toggled)

    @pyqtProperty(float)
    def thumbPos(self) -> float:
        return self._thumb_pos

    @thumbPos.setter
    def thumbPos(self, val: float):
        self._thumb_pos = val
        self.update()

    def _on_toggled(self, checked: bool):
        self._thumb_pos = 1.0 if checked else 0.0
        self.update()

    def sizeHint(self) -> QSize:
        return QSize(46, 24)

    def paintEvent(self, event):
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        pal = self.palette()

        w, h = float(self.width()), float(self.height())
        pill_h = min(h - 2.0, 24.0)
        pill_w = max(w - 2.0, pill_h * 1.8)
        x0 = (w - pill_w) / 2.0
        y0 = (h - pill_h) / 2.0
        radius = pill_h / 2.0

        track_color = pal.color(QPalette.ColorRole.Highlight) if self.isChecked() else pal.color(QPalette.ColorRole.Midlight)
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(track_color)
        p.drawRoundedRect(QRectF(x0, y0, pill_w, pill_h), radius, radius)

        margin = 3.0
        thumb_d = pill_h - margin * 2.0
        min_x = x0 + margin
        max_x = x0 + pill_w - margin - thumb_d
        tx = min_x + (max_x - min_x) * self._thumb_pos
        ty = y0 + margin

        thumb_color = pal.color(QPalette.ColorRole.HighlightedText) if self.isChecked() else pal.color(QPalette.ColorRole.Base)
        p.setBrush(thumb_color)
        p.drawEllipse(QRectF(tx, ty, thumb_d, thumb_d))


class ActionCard(QFrame):
    """Selectable option card using native system palette roles."""

    def __init__(self, radio: QRadioButton, title: str, desc: str, parent=None):
        super().__init__(parent)
        self.radio = radio
        self.setObjectName("ActionCard")
        self.setFrameShape(QFrame.Shape.StyledPanel)
        self.setCursor(Qt.CursorShape.PointingHandCursor)

        lay = QHBoxLayout(self)
        lay.setContentsMargins(14, 10, 14, 10)
        lay.setSpacing(12)

        radio.setText("")
        lay.addWidget(radio, 0, Qt.AlignmentFlag.AlignTop)

        text_col = QVBoxLayout()
        text_col.setSpacing(2)
        self.title_lbl = label(title, bold=True)
        self.desc_lbl = label(desc)
        text_col.addWidget(self.title_lbl)
        text_col.addWidget(self.desc_lbl)
        lay.addLayout(text_col, 1)

        radio.toggled.connect(self._sync_state)
        self._sync_state(radio.isChecked())

    def _sync_state(self, checked: bool):
        self.setProperty("selected", checked and self.isEnabled())
        self.style().unpolish(self)
        self.style().polish(self)

    def setEnabled(self, enabled: bool):
        super().setEnabled(enabled)
        self.radio.setEnabled(enabled)
        self.setCursor(Qt.CursorShape.PointingHandCursor if enabled else Qt.CursorShape.ArrowCursor)
        self._sync_state(self.radio.isChecked())

    def mousePressEvent(self, event):
        if self.isEnabled() and event.button() == Qt.MouseButton.LeftButton:
            self.radio.setChecked(True)
        super().mousePressEvent(event)

class RatioPreview(QWidget):
    """Small proportional aspect-ratio preview."""

    def __init__(self, ratio: str, parent=None):
        super().__init__(parent)
        self.ratio = ratio
        self.setFixedSize(68, 44)

    def paintEvent(self, event):
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)

        try:
            w, h = map(float, re.split(r"[-:x/]", self.ratio))
            if w <= 0 or h <= 0:
                return
        except (ValueError, TypeError):
            return

        # Fit the rectangle inside a consistent preview area.
        max_w, max_h = 60.0, 36.0
        scale = min(max_w / w, max_h / h)

        rect_w = w * scale
        rect_h = h * scale

        x = (self.width() - rect_w) / 2
        y = (self.height() - rect_h) / 2

        pal = self.palette()

        p.setPen(pal.color(QPalette.ColorRole.Highlight))
        p.setBrush(pal.color(QPalette.ColorRole.AlternateBase))
        p.drawRoundedRect(
            QRectF(x, y, rect_w, rect_h),
            2, 2
        )

class RatioTile(QFrame):
    """Selectable tile for an aspect ratio inside a responsive multi-column grid."""

    def __init__(self, ratio: str, is_suggested: bool, parent=None):
        super().__init__(parent)
        self.ratio = ratio
        self.setObjectName("RatioTile")
        self.setFrameShape(QFrame.Shape.StyledPanel)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setMinimumWidth(165)

        lay = QHBoxLayout(self)
        lay.setContentsMargins(12, 10, 12, 10)
        lay.setSpacing(10)

        self.checkbox = QCheckBox()
        self.checkbox.setChecked(is_suggested)
        lay.addWidget(self.checkbox, 0, Qt.AlignmentFlag.AlignVCenter)

        col = QVBoxLayout()
        col.setSpacing(2)
        col.addWidget(label(ratio, wrap=False, bold=True, point_delta=1))
        if is_suggested:
            col.addWidget(label("Connected display", wrap=False, point_delta=-1))
        lay.addLayout(col, 1)

        self.preview = RatioPreview(ratio)
        lay.addWidget(self.preview, 0, Qt.AlignmentFlag.AlignCenter)

        self.checkbox.toggled.connect(self._sync_state)
        self._sync_state(is_suggested)

    def isChecked(self) -> bool:
        return self.checkbox.isChecked()

    def setChecked(self, checked: bool):
        self.checkbox.setChecked(checked)

    def _sync_state(self, checked: bool):
        self.setProperty("selected", checked)
        self.style().unpolish(self)
        self.style().polish(self)

    def mousePressEvent(self, event):
        if event.button() == Qt.MouseButton.LeftButton:
            self.checkbox.toggle()
        super().mousePressEvent(event)


class RatioGrid(QWidget):
    """Responsive grid that reflows aspect-ratio tiles across columns & rows on resize."""

    def __init__(self, tiles: list[RatioTile], parent=None):
        super().__init__(parent)
        self.tiles = tiles
        self._cols = 0
        self.grid = QGridLayout(self)
        self.grid.setContentsMargins(0, 0, 0, 0)
        self.grid.setSpacing(10)
        self._relayout(force=True)

    def resizeEvent(self, event):
        super().resizeEvent(event)
        self._relayout()

    def _relayout(self, force: bool = False):
        if not self.tiles:
            return
        avail = max(self.width(), 1)
        min_tile_w = 185
        cols = max(1, min(len(self.tiles), avail // min_tile_w))
        if cols == self._cols and not force:
            return
        self._cols = cols

        while self.grid.count():
            self.grid.takeAt(0)

        for idx, tile in enumerate(self.tiles):
            r, c = divmod(idx, cols)
            self.grid.addWidget(tile, r, c)

        for c in range(cols):
            self.grid.setColumnStretch(c, 1)



class SeriesCheck(QCheckBox):
    """Series checkbox that can show 'some characters' (partially checked); clicking always means all or none."""

    def nextCheckState(self):
        self.setCheckState(Qt.CheckState.Unchecked if self.checkState() == Qt.CheckState.Checked
                           else Qt.CheckState.Checked)


def _wrapped_name_label(text: str, bold: bool) -> QLabel:
    lab = label(wrappable(text), wrap=True, bold=bold)
    # Width comes only from the grid (Ignored), never from the text; height follows the width.
    pol = QSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
    pol.setHeightForWidth(True)
    lab.setSizePolicy(pol)
    lab.setMinimumWidth(1)
    lab.setAlignment(Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignTop)
    return lab


class SeriesTile(QFrame):
    """Selectable tile for one wallpaper series: checkbox + name that wraps onto several lines. A series
    with more than one character also gets an expander (the drawer with the characters is owned by the grid)
    and its checkbox shows all / some / none of the characters."""

    allToggled = pyqtSignal(bool)        # the checkbox / tile was clicked: select (True) or clear (False) everything
    expandToggled = pyqtSignal(bool)

    def __init__(self, name: str, kind: str, n_chars: int, parent=None):
        super().__init__(parent)
        self.name = name
        self.n_chars = n_chars
        self.drawer = None               # CharPanel, created on first expand
        self.expanded = False
        self.setObjectName("SeriesTile")
        self.setFrameShape(QFrame.Shape.StyledPanel)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setToolTip(name)

        lay = QHBoxLayout(self)
        lay.setContentsMargins(12, 8, 8, 8)
        lay.setSpacing(10)

        self.checkbox = SeriesCheck()
        self.checkbox.setTristate(n_chars > 1)
        self.checkbox.clicked.connect(lambda _c=False: self.allToggled.emit(
            self.checkbox.checkState() != Qt.CheckState.Unchecked))
        lay.addWidget(self.checkbox, 0, Qt.AlignmentFlag.AlignTop)

        col = QVBoxLayout()
        col.setSpacing(2)
        col.addWidget(_wrapped_name_label(name, bold=True))
        if kind == "nsfw":
            col.addWidget(label("NSFW only", wrap=False, point_delta=-1))
        self.count_lbl = label("", wrap=False, point_delta=-1)
        self.count_lbl.setVisible(n_chars > 1)
        col.addWidget(self.count_lbl)
        col.addStretch(1)
        lay.addLayout(col, 1)

        self.expander = QToolButton()
        self.expander.setArrowType(Qt.ArrowType.RightArrow)
        self.expander.setAutoRaise(True)
        self.expander.setCheckable(True)
        self.expander.setToolTip("Choose individual characters")
        self.expander.setVisible(n_chars > 1)
        self.expander.toggled.connect(self._on_expand)
        lay.addWidget(self.expander, 0, Qt.AlignmentFlag.AlignTop)

    def _on_expand(self, on: bool):
        self.expanded = on
        self.expander.setArrowType(Qt.ArrowType.DownArrow if on else Qt.ArrowType.RightArrow)
        self.expandToggled.emit(on)

    def set_progress(self, ticked: int, total: int):
        """Show how many of the series' characters are ticked (or plain checked / unchecked for a series without a drawer)."""
        if total > 1:
            state = (Qt.CheckState.Unchecked if ticked == 0 else
                     Qt.CheckState.Checked if ticked == total else Qt.CheckState.PartiallyChecked)
            self.count_lbl.setText(f"{ticked} of {total} characters")
        else:
            state = Qt.CheckState.Checked if ticked else Qt.CheckState.Unchecked
        self.checkbox.blockSignals(True)
        self.checkbox.setCheckState(state)
        self.checkbox.blockSignals(False)
        self.setProperty("selected", ticked > 0)
        self.style().unpolish(self)
        self.style().polish(self)

    def mousePressEvent(self, event):
        if event.button() == Qt.MouseButton.LeftButton and not self.expander.underMouse():
            self.checkbox.click()
        super().mousePressEvent(event)


class CharTile(QFrame):
    """One character inside a series drawer."""

    toggled = pyqtSignal(bool)

    def __init__(self, name: str, checked: bool, parent=None):
        super().__init__(parent)
        self.name = name
        self.setObjectName("CharTile")
        self.setFrameShape(QFrame.Shape.StyledPanel)
        self.setCursor(Qt.CursorShape.PointingHandCursor)
        self.setToolTip(name)
        lay = QHBoxLayout(self)
        lay.setContentsMargins(10, 6, 10, 6)
        lay.setSpacing(8)
        self.checkbox = QCheckBox()
        self.checkbox.setChecked(checked)
        self.checkbox.toggled.connect(self._changed)
        lay.addWidget(self.checkbox, 0, Qt.AlignmentFlag.AlignTop)
        lay.addWidget(_wrapped_name_label(pretty_character(name), bold=False), 1)
        self._style(checked)

    def _style(self, checked: bool):
        self.setProperty("selected", checked)
        self.style().unpolish(self)
        self.style().polish(self)

    def _changed(self, checked: bool):
        self._style(checked)
        self.toggled.emit(checked)

    def set_checked_silently(self, checked: bool):
        self.checkbox.blockSignals(True)
        self.checkbox.setChecked(checked)
        self.checkbox.blockSignals(False)
        self._style(checked)

    def mousePressEvent(self, event):
        if event.button() == Qt.MouseButton.LeftButton:
            self.checkbox.toggle()
        super().mousePressEvent(event)


class SeriesGrid(QWidget):
    """Matrix of tiles. The number of columns follows the width (and so the rows follow the count),
    recomputed whenever the window is resized; columns are equal width, so a long name wraps instead of
    stretching its column. A tile that is expanded gets its `drawer` as a full-width row right below its row."""

    def __init__(self, tiles: list, min_tile_w: int = 210, parent=None):
        super().__init__(parent)
        self.tiles = tiles
        self.min_tile_w = min_tile_w
        self._cols = 0
        self.grid = QGridLayout(self)
        self.grid.setContentsMargins(0, 0, 0, 0)
        self.grid.setSpacing(10)
        for t in tiles:
            t.setParent(self)
        self.relayout(force=True)

    def columns(self) -> int:
        return self._cols

    def resizeEvent(self, event):
        super().resizeEvent(event)
        self.relayout()

    def relayout(self, force: bool = False):
        if not self.tiles:
            return
        spacing = self.grid.horizontalSpacing()
        avail = max(self.width(), 1)
        cols = max(1, min(len(self.tiles), (avail + spacing) // (self.min_tile_w + spacing)))
        if cols == self._cols and not force:
            return
        self._cols = cols
        while self.grid.count():
            self.grid.takeAt(0)
        for c in range(self.grid.columnCount()):
            self.grid.setColumnStretch(c, 0)
        for t in self.tiles:
            drawer = getattr(t, "drawer", None)
            if drawer is not None:
                drawer.hide()
        row = 0
        for start in range(0, len(self.tiles), cols):
            chunk = self.tiles[start:start + cols]
            for c, tile in enumerate(chunk):
                self.grid.addWidget(tile, row, c)
            row += 1
            for tile in chunk:
                drawer = getattr(tile, "drawer", None)
                if drawer is not None and tile.expanded:
                    self.grid.addWidget(drawer, row, 0, 1, cols)
                    drawer.show()
                    row += 1
        for c in range(cols):
            self.grid.setColumnStretch(c, 1)
            self.grid.setColumnMinimumWidth(c, 0)
        self.grid.invalidate()
        self.updateGeometry()


class CharPanel(QFrame):
    """Drawer under an expanded series: its characters as a reflowing matrix, with select all / none."""

    def __init__(self, series: str, chars: list, state: dict, parent=None):
        super().__init__(parent)
        self.setObjectName("CharPanel")
        self.setFrameShape(QFrame.Shape.StyledPanel)
        self.tiles = [CharTile(c, state.get(c, True)) for c in chars]
        lay = QVBoxLayout(self)
        lay.setContentsMargins(12, 10, 12, 12)
        lay.setSpacing(8)
        bar = QHBoxLayout()
        bar.addWidget(label(f"Characters in {pretty_character(series)}", bold=True), 1)
        self.all_btn = QPushButton("All")
        self.none_btn = QPushButton("None")
        bar.addWidget(self.all_btn)
        bar.addWidget(self.none_btn)
        lay.addLayout(bar)
        self.grid = SeriesGrid(self.tiles, min_tile_w=160)
        lay.addWidget(self.grid)


class ScrollPage(QWizardPage):
    """Wizard page whose content lives in a scroll area: when the window is smaller than the
    content needs, scrollbars appear instead of the widgets being cropped.
    Build the page's layout on `self.body` instead of `self`."""

    def __init__(self):
        super().__init__()
        self.body = QWidget()
        self.body.setAutoFillBackground(False)
        area = QScrollArea()
        area.setWidgetResizable(True)
        area.setFrameShape(QFrame.Shape.NoFrame)
        area.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAsNeeded)
        area.viewport().setAutoFillBackground(False)
        area.setWidget(self.body)
        self.area = area
        outer = QVBoxLayout(self)
        outer.setContentsMargins(0, 0, 0, 0)
        outer.addWidget(area)


class StartPage(ScrollPage):
    def __init__(self):
        super().__init__()
        self.setTitle("WallpaperChanger")
        self.setSubTitle("Choose what you want to do.")

        self._action = "install"
        self.buttons = {}

        layout = QVBoxLayout(self.body)
        layout.setSpacing(18)

        def create_button(key, title, description, large=False):
            button = QPushButton(f"{title}\n{description}")
            button.setObjectName("StartActionButton")
            button.setCursor(Qt.CursorShape.PointingHandCursor)
            button.setMinimumHeight(large and 112 or 82)
            button.setSizePolicy(
                QSizePolicy.Policy.Expanding,
                QSizePolicy.Policy.Fixed,
            )

            if large:
                button.setObjectName("InstallActionButton")

            button.clicked.connect(
                lambda checked=False, action=key: self.choose_action(action)
            )

            self.buttons[key] = button
            return button

        # Main install button, centered and approximately 2/3 width.
        install_row = QHBoxLayout()
        install_row.addStretch(1)

        install_button = create_button(
            "install",
            "Install WallpaperChanger",
            "Install or reinstall scripts, wallpapers and themes.",
            large=True,
        )
        install_row.addWidget(install_button, 2)
        install_row.addStretch(1)
        layout.addLayout(install_row)

        # Update section.
        update_group = QGroupBox("Update")
        update_layout = QHBoxLayout(update_group)
        update_layout.setSpacing(12)

        update_layout.addWidget(create_button(
            "update_scripts",
            "Update scripts",
            "Copy new and changed scripts.",
        ))
        update_layout.addWidget(create_button(
            "update_wallpapers",
            "Sync wallpapers",
            "Copy new and updated wallpapers.",
        ))

        layout.addWidget(update_group)

        # Extras section.
        extras_group = QGroupBox("Extras")
        extras_layout = QHBoxLayout(extras_group)
        extras_layout.setSpacing(12)

        extras_layout.addWidget(create_button(
            "thumbnails",
            "Thumbnail watcher",
            "Keep the picker's thumbnails up to date.",
        ))
        extras_layout.addWidget(create_button(
            "zen",
            "Zen Browser integration",
            "Set up live theme reloading.",
        ))

        layout.addWidget(extras_group)
        layout.addStretch()

        self.initializePage()

    def choose_action(self, action):
        self._action = action
        self.wizard().next()

    def initializePage(self):
        installed = CONFIG_DIR.is_dir()
        wallpapers_installed = WALLS_DIR.is_dir()

        self.buttons["update_scripts"].setEnabled(installed)
        self.buttons["thumbnails"].setEnabled(installed)
        self.buttons["update_wallpapers"].setEnabled(wallpapers_installed)

        requested = getattr(self.wizard(), "requested_action", None)
        button = self.buttons.get(requested)
        if button is not None and button.isEnabled():
            self._action = requested
            button.setDefault(True)
            button.setFocus()
            title = next(name for key, name, _d, _f in ACTIONS if key == requested)
            self.setSubTitle("Requested action: {}. Confirm or choose another.".format(title))

    def action(self):
        return self._action

    def nextId(self):
        if self._action != "install":
            return P_RUN

        if CONFIG_DIR.is_dir():
            return P_EXISTING

        return P_SOURCE



class ExistingPage(ScrollPage):
    def __init__(self):
        super().__init__()
        self.setTitle("Existing files found")
        self.setSubTitle(
            "Choose what happens to what is already on this system. "
            "Nothing is deleted unless you say so."
        )

        lay = QVBoxLayout(self.body)
        lay.setSpacing(14)

        split_row = QHBoxLayout()
        split_row.setSpacing(14)

        self.cfg_buttons = []
        self.wall_buttons = []

        def create_choice_group(title, options, buttons):
            box = QGroupBox(title)
            v = QVBoxLayout(box)
            v.setContentsMargins(12, 14, 12, 12)
            v.setSpacing(8)

            for index, option in enumerate(options):
                button = QPushButton(option)
                button.setCheckable(True)
                button.setAutoExclusive(True)
                button.setMinimumHeight(42)
                button.setCursor(Qt.CursorShape.PointingHandCursor)
                button.setStyleSheet("""
                    QPushButton {
                        text-align: left;
                        padding: 9px 12px;
                        border: 1px solid palette(mid);
                        border-radius: 6px;
                        background: palette(base);
                    }
                    QPushButton:hover {
                        border-color: palette(highlight);
                    }
                    QPushButton:checked {
                        border: 2px solid palette(highlight);
                        background: palette(alternate-base);
                        font-weight: 600;
                    }
                """)

                if index == 0:
                    button.setChecked(True)

                buttons.append(button)
                v.addWidget(button)

            v.addStretch()
            return box

        self.cfg_combo = None
        self.wall_combo = None

        if CONFIG_DIR.is_dir():
            split_row.addWidget(create_choice_group(
                "Scripts",
                [
                    "Update scripts and keep settings",
                    "Delete and install clean",
                    "Leave untouched",
                ],
                self.cfg_buttons,
            ), 1)

        if WALLS_DIR.is_dir():
            split_row.addWidget(create_choice_group(
                "Wallpapers",
                [
                    "Keep existing and add/update from source",
                    "Keep existing and copy nothing",
                    "Delete everything first, then copy",
                ],
                self.wall_buttons,
            ), 1)

        if split_row.count():
            lay.addLayout(split_row)

        self.make_pictures = None
        if not PICTURES.is_dir():
            self.make_pictures = QCheckBox(
                f"Create {PICTURES} (it does not exist)"
            )
            self.make_pictures.setChecked(True)
            lay.addWidget(self.make_pictures)

        lay.addStretch()

    def answers(self):
        cfg = next(
            (i for i, button in enumerate(self.cfg_buttons)
             if button.isChecked()),
            0,
        )
        wall = next(
            (i for i, button in enumerate(self.wall_buttons)
             if button.isChecked()),
            0,
        )

        return cfg, wall


    def nextId(self):
        # Nothing will be copied: skip source selection and aspect ratios.
        if self.wall_buttons and self.wall_buttons[1].isChecked():
            return P_EXTRAS

        # Wallpapers already exist: go directly to aspect-ratio selection.
        if WALLS_DIR.is_dir():
            return P_OPTIONS

        # No existing wallpapers: source selection is required.
        return P_SOURCE

    def answers(self) -> dict:
        a = {}

        if self.cfg_buttons:
            c = next(
                (i for i, button in enumerate(self.cfg_buttons)
                if button.isChecked()),
                0,
            )
            a["DELETE_CONFIG_DIR"] = yn(c == 1)
            a["COPY_SCRIPTS"] = yn(c == 0)

        if self.wall_buttons:
            w = next(
                (i for i, button in enumerate(self.wall_buttons)
                if button.isChecked()),
                0,
            )
            a["DELETE_WALLPAPERS_DIR"] = yn(w == 2)
            a["COPY_WALLPAPERS"] = yn(w in (0, 2))

        if self.make_pictures:
            a["CREATE_PICTURES_DIR"] = yn(self.make_pictures.isChecked())

            # Only enable wallpaper copying when the directory is being created.
            if not self.wall_buttons:
                a["COPY_WALLPAPERS"] = yn(self.make_pictures.isChecked())

        return a

    def describe(self) -> list:
        out = []

        if self.cfg_buttons:
            c = next(
                (i for i, button in enumerate(self.cfg_buttons)
                if button.isChecked()),
                0,
            )
            out.append([
                "- Scripts: updated, settings kept",
                "- Scripts: REMOVED, then installed clean",
                "- Scripts: left untouched",
            ][c])

        if self.wall_buttons:
            w = next(
                (i for i, button in enumerate(self.wall_buttons)
                if button.isChecked()),
                0,
            )
            out.append([
                "- Wallpapers: kept, new ones added",
                "- Wallpapers: kept, nothing copied",
                "- Wallpapers: EVERYTHING DELETED first",
            ][w])

        if self.make_pictures and self.make_pictures.isChecked():
            out.append(f"- {PICTURES} will be created")

        return out


class SourcePage(ScrollPage):
    def __init__(self):
        super().__init__()
        self.setTitle("Wallpapers")
        self.setSubTitle("Where should the wallpapers come from?")
        self.lay = QVBoxLayout(self.body)
        self.group = QButtonGroup(self)
        self.folder = QLineEdit()
        self.folder.setPlaceholderText("Folder containing sfw/ (and optionally nsfw/)")
        browse = QPushButton("Browse...")
        browse.clicked.connect(self._browse)
        self.url = QLineEdit()
        self.url.setPlaceholderText("https://github.com/user/wallpapers.git")
        self.created = False

        for i, text in enumerate(["Use the bundled default wallpapers",
                                  "Use my own folder", "Clone a git repository of wallpapers"]):
            rb = QRadioButton(text)
            self.group.addButton(rb, i)
            self.lay.addWidget(rb)
            if i == 1:
                row = QHBoxLayout()
                row.addWidget(self.folder)
                row.addWidget(browse)
                self.lay.addLayout(row)
            if i == 2:
                self.lay.addWidget(self.url)
        self.group.button(0).setChecked(True)
        self.lay.addWidget(label(RULES))
        self.lay.addStretch()

    def _browse(self):
        d = QFileDialog.getExistingDirectory(self, "Wallpapers folder", str(HOME))
        if d:
            self.folder.setText(d)
            self.group.button(1).setChecked(True)

    def source_dir(self) -> Path:
        return REPO_WALLS if (REPO_WALLS.exists() or REPO_WALLS.is_symlink()) else DEFAULT_WALLS

    def validatePage(self) -> bool:
        if self.created:                                    # user came back and may have chosen differently
            self._undo()
            self.created = False
        choice = self.group.checkedId()
        if choice == 0:
            return True
        created = False
        try:
            if choice == 1:
                src = Path(self.folder.text().strip()).expanduser()
                if not src.is_dir():
                    return self._fail("Pick an existing folder.")
                os.symlink(src.resolve(), REPO_WALLS)
                created = True
            else:
                url = self.url.text().strip()
                if not url:
                    return self._fail("Paste the repository link.")
                if not shutil.which("git"):
                    return self._fail("git is not installed.")
                ok, msg = self._clone(url)
                if not ok:
                    return self._fail("Cloning failed:\n" + msg)
                created = True
            if query_source(REPO_WALLS)["invalid"]:
                self._undo()
                return self._fail("That folder does not have a valid structure.\n\n" + RULES)
            self.created = True
            return True
        except OSError as e:
            if created:
                self._undo()
            return self._fail(str(e))

    def _undo(self):
        if REPO_WALLS.is_symlink():
            REPO_WALLS.unlink()
        elif REPO_WALLS.is_dir():
            shutil.rmtree(REPO_WALLS, ignore_errors=True)   # only ever the clone this page just made

    def _fail(self, text) -> bool:
        QMessageBox.warning(self, "Wallpapers", text)
        return False

    def _clone(self, url):
        dlg = QProgressDialog("Cloning the repository...", "Cancel", 0, 0, self)
        dlg.setWindowModality(Qt.WindowModality.WindowModal)
        dlg.setMinimumDuration(0)
        proc = QProcess(self)
        env = QProcessEnvironment.systemEnvironment()
        env.insert("GIT_TERMINAL_PROMPT", "0")              # fail instead of waiting for a login on a terminal
        proc.setProcessEnvironment(env)
        proc.setProcessChannelMode(QProcess.ProcessChannelMode.MergedChannels)
        loop = QEventLoop()
        proc.finished.connect(loop.quit)
        proc.errorOccurred.connect(loop.quit)
        dlg.canceled.connect(proc.kill)
        proc.start("git", ["clone", "--depth", "1", url, str(REPO_WALLS)])
        dlg.show()
        loop.exec()
        dlg.close()
        ok = proc.exitStatus() == QProcess.ExitStatus.NormalExit and proc.exitCode() == 0
        if not ok:
            self._undo()
        return ok, bytes(proc.readAllStandardOutput()).decode(errors="replace")[-600:]


class OptionsPage(ScrollPage):
    def __init__(self):
        super().__init__()
        self.setTitle("Aspect ratios & wallpapers")
        self.lay = QVBoxLayout(self.body)
        self.lay.setSpacing(14)
        self.tiles = []
        self.nsfw_switch = SwitchToggle()
        self.q = None
        self.src = None
        self._series_cache = {}
        self._chars_cache = {}

    def _clear_layout(self, layout):
        while layout.count():
            item = layout.takeAt(0)
            if item.widget():
                item.widget().deleteLater()
            elif item.layout():
                self._clear_layout(item.layout())

    def initializePage(self):
        self._clear_layout(self.lay)
        self.tiles = []

        src = self.wizard().page(P_SOURCE).source_dir()
        q = query_source(src)
        if q["invalid"]:                                       # same fallback the installer applies
            src = DEFAULT_WALLS
            q = query_source(src)
        self.q = q
        self.src = src
        self._series_cache = {}
        self._chars_cache = {}
        self.setSubTitle("Review detected displays, select aspect ratios, and choose wallpaper sets.")

        suggested = q["suggested"] or qt_screen_fallback(src, q["ratios"])
        display_lines = [
            format_detected_line(ln)
            for ln in q["info"]
            if ln.strip() and not ln.strip().lower().startswith("connected displays")
        ]
        if not display_lines and suggested:
            display_lines = [f"Matched ratio  →  {r}" for r in suggested]

        if display_lines:
            detected_box = QFrame()
            detected_box.setObjectName("DetectedBox")
            detected_box.setFrameShape(QFrame.Shape.StyledPanel)
            d_lay = QVBoxLayout(detected_box)
            d_lay.setContentsMargins(20, 12, 20, 12)
            d_lay.setSpacing(6)
            d_lay.addWidget(label("Detected displays", bold=True, point_delta=1, align=Qt.AlignmentFlag.AlignCenter))
            for d_line in display_lines:
                d_lay.addWidget(label(d_line, bold=True, point_delta=2, align=Qt.AlignmentFlag.AlignCenter))

            center_row = QHBoxLayout()
            center_row.addStretch()
            center_row.addWidget(detected_box)
            center_row.addStretch()
            self.lay.addLayout(center_row)

        self.lay.addWidget(label("Aspect ratios to install", bold=True))

        if len(q["ratios"]) > 1:
            for r in q["ratios"]:
                is_sug = (r in suggested) if suggested else True
                self.tiles.append(RatioTile(r, is_sug))
            self.lay.addWidget(RatioGrid(self.tiles))
        else:
            only = q["ratios"][0] if q["ratios"] else "-"
            self.lay.addWidget(label(f"Only {only} is available in this wallpaper source."))

        self.nsfw_switch = SwitchToggle()
        self.nsfw_switch.setChecked(False)
        nsfw_lbl = label("NSFW wallpapers", bold=True)
        nsfw_lbl.setCursor(Qt.CursorShape.PointingHandCursor)
        nsfw_lbl.mousePressEvent = lambda _e: self.nsfw_switch.toggle()

        if q["nsfw"]:
            row = QHBoxLayout()
            row.addStretch()
            row.addWidget(self.nsfw_switch, 0, Qt.AlignmentFlag.AlignVCenter)
            row.addSpacing(10)
            row.addWidget(nsfw_lbl, 0, Qt.AlignmentFlag.AlignVCenter)
            row.addStretch()
            self.lay.addLayout(row)

        self.lay.addStretch()

    def nextId(self):
        return P_SERIES if self.wizard().page(P_SERIES).is_needed() else P_EXTRAS

    def chosen_ratios(self):
        if not self.tiles:                                   # a single ratio: nothing to pick, it is the one
            return list((self.q or {}).get("ratios", []))
        return [t.ratio for t in self.tiles if t.isChecked()]

    def nsfw_selected(self) -> bool:
        return bool(self.q and self.q["nsfw"] and self.nsfw_switch.isChecked())

    def series_candidates(self) -> list:
        """[(name, kind)] for the current ratio + NSFW choice, no duplicates across ratios."""
        if not self.q or self.src is None:
            return []
        ratios, nsfw = self.chosen_ratios(), self.nsfw_selected()
        key = (str(self.src), nsfw, tuple(ratios))
        if key not in self._series_cache:
            self._series_cache[key] = query_series(self.src, ratios, nsfw)
        return self._series_cache[key]

    def series_characters(self) -> dict:
        """{series: [characters]} for the same ratio + NSFW choice (NSFW-only characters only when NSFW is on)."""
        if not self.q or self.src is None:
            return {}
        ratios, nsfw = self.chosen_ratios(), self.nsfw_selected()
        key = (str(self.src), nsfw, tuple(ratios))
        if key not in self._chars_cache:
            self._chars_cache[key] = query_characters(self.src, ratios, nsfw)
        return self._chars_cache[key]

    def validatePage(self):
        if self.tiles and not self.chosen_ratios():
            QMessageBox.information(self, "Aspect ratios", "Select at least one aspect ratio.")
            return False
        return True

    def answers(self) -> dict:
        a = {"NSFW": yn(self.nsfw_switch.isChecked())}
        if self.tiles:
            a["RATIOS"] = " ".join(self.chosen_ratios())
        return a




class SeriesPage(ScrollPage):
    """Which wallpaper series to install, and for series with several characters which characters. Only shown
    when more than one series is available for the chosen aspect ratios and NSFW setting; rebuilt every time
    the page is entered. A group wallpaper (rem-ram-1.png) is installed only if all its characters are ticked."""

    def __init__(self):
        super().__init__()
        self.setTitle("Wallpaper series")
        self.setSubTitle("Choose which series to install. Series with several characters have an arrow to pick "
                         "individual characters. Only what your aspect ratios and NSFW choice offer is listed.")
        # a stable viewport width: an appearing scrollbar must not change the column count and flip-flop
        self.area.setVerticalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOn)
        self.lay = QVBoxLayout(self.body)
        self.lay.setSpacing(12)
        self.tiles = []
        self.grid = None
        self._sel = {}              # series (one character or none) -> ticked; survives going back and forth
        self._csel = {}             # series (several characters) -> {character: ticked}
        self._chars = {}            # series -> [characters] when there is more than one
        self._names = []
        self.count_lbl = QLabel()

    def _opts(self) -> "OptionsPage":
        return self.wizard().page(P_OPTIONS)

    def is_needed(self) -> bool:
        return len(self._opts().series_candidates()) > 1

    def _clear_layout(self, layout):
        while layout.count():
            item = layout.takeAt(0)
            if item.widget():
                w = item.widget()
                w.hide()                  # gone at once, not only when the event loop gets to deleteLater
                w.setParent(None)
                w.deleteLater()
            elif item.layout():
                self._clear_layout(item.layout())

    # --- state helpers -------------------------------------------------------------------------
    def _multi(self, name: str) -> bool:
        return name in self._chars

    def _ticked(self, name: str) -> list:
        cs = self._csel.get(name, {})
        return [c for c in self._chars.get(name, []) if cs.get(c, True)]

    def _on(self, name: str) -> bool:
        return bool(self._ticked(name)) if self._multi(name) else self._sel.get(name, True)

    def _tile(self, name: str):
        return next((t for t in self.tiles if t.name == name), None)

    def _refresh_tile(self, name: str):
        tile = self._tile(name)
        if tile is None:
            return
        if self._multi(name):
            tile.set_progress(len(self._ticked(name)), len(self._chars[name]))
        else:
            tile.set_progress(1 if self._sel.get(name, True) else 0, 1)

    # --- build -----------------------------------------------------------------------------------
    def initializePage(self):
        self._clear_layout(self.lay)
        items = self._opts().series_candidates()
        all_chars = self._opts().series_characters()
        self._names = [n for n, _k in items]
        self._chars = {n: all_chars[n] for n in self._names if len(all_chars.get(n, [])) > 1}
        self.tiles = []

        self.count_lbl = QLabel()
        select_all = QPushButton("Select all")
        select_none = QPushButton("Select none")
        select_all.clicked.connect(lambda: self._set_all(True))
        select_none.clicked.connect(lambda: self._set_all(False))
        bar = QHBoxLayout()
        bar.addWidget(label("Series to install", bold=True), 1)
        bar.addWidget(self.count_lbl)
        bar.addSpacing(8)
        bar.addWidget(select_all)
        bar.addWidget(select_none)
        self.lay.addLayout(bar)

        for name, kind in items:
            tile = SeriesTile(name, kind, len(self._chars.get(name, [])))
            tile.allToggled.connect(lambda on, n=name: self._series_clicked(n, on))
            tile.expandToggled.connect(lambda ex, n=name: self._expand(n, ex))
            self.tiles.append(tile)
        self.grid = SeriesGrid(self.tiles)
        self.lay.addWidget(self.grid)
        self.lay.addStretch(1)
        for name in self._names:
            self._refresh_tile(name)
        self._update_count()

    def _make_panel(self, name: str) -> CharPanel:
        cs = self._csel.setdefault(name, {})
        panel = CharPanel(name, self._chars[name], cs)
        panel.setParent(self.grid)
        for ct in panel.tiles:
            ct.toggled.connect(lambda on, n=name, c=ct.name: self._char_toggled(n, c, on))
        panel.all_btn.clicked.connect(lambda _=False, n=name: self._series_clicked(n, True))
        panel.none_btn.clicked.connect(lambda _=False, n=name: self._series_clicked(n, False))
        return panel

    def _expand(self, name: str, expanded: bool):
        tile = self._tile(name)
        if tile is None:
            return
        if expanded and tile.drawer is None:
            tile.drawer = self._make_panel(name)
        self.grid.relayout(force=True)

    # --- changes -----------------------------------------------------------------------------------
    def _series_clicked(self, name: str, on: bool):
        if self._multi(name):
            cs = self._csel.setdefault(name, {})
            for c in self._chars[name]:
                cs[c] = on
            tile = self._tile(name)
            if tile is not None and tile.drawer is not None:
                for ct in tile.drawer.tiles:
                    ct.set_checked_silently(on)
        else:
            self._sel[name] = on
        self._refresh_tile(name)
        self._update_count()

    def _char_toggled(self, name: str, char: str, on: bool):
        self._csel.setdefault(name, {})[char] = on
        self._refresh_tile(name)
        self._update_count()

    def _set_all(self, on: bool):
        for name in self._names:
            self._series_clicked(name, on)

    def _update_count(self):
        self.count_lbl.setText(f"{len(self.selected())} of {len(self._names)} selected")

    def selected(self) -> list:
        return [n for n in self._names if self._on(n)]

    def _partial(self) -> list:
        """Selected series where some characters are left out."""
        return [n for n in self.selected() if self._multi(n) and len(self._ticked(n)) < len(self._chars[n])]

    def _everything(self) -> bool:
        return len(self.selected()) == len(self._names) and not self._partial()

    def nextId(self):
        return P_EXTRAS

    def validatePage(self):
        if not self.selected():
            QMessageBox.information(self, "Wallpaper series", "Select at least one series.")
            return False
        return True

    def answers(self) -> dict:
        if not self.is_needed():
            return {}
        if self._everything():
            return {"SERIES": "ALL"}                  # nothing unticked: the installer then applies no filter at all
        partial = set(self._partial())
        lines = [f"{n}:{'+'.join(self._ticked(n))}" if n in partial else n for n in self.selected()]
        return {"SERIES": "\n".join(lines)}

    def describe(self):
        if not self.is_needed():
            return None
        sel = self.selected()
        if self._everything():
            return f"- Series: all {len(sel)}"
        shown = ", ".join(sel[:8]) + (f" and {len(sel) - 8} more" if len(sel) > 8 else "")
        extra = f"; characters left out in {len(self._partial())}" if self._partial() else ""
        return f"- Series: {len(sel)} of {len(self._names)} ({shown}){extra}"


class ExtrasPage(ScrollPage):
    def __init__(self):
        super().__init__()
        self.setTitle("Extras")
        self.setSubTitle(
            "Choose which optional actions should be performed."
        )

        lay = QVBoxLayout(self.body)
        lay.setSpacing(12)

        def create_option(title, description, checked=False):
            card = QFrame()
            card.setObjectName("ExtraOption")
            card.setFrameShape(QFrame.Shape.StyledPanel)
            card.setCursor(Qt.CursorShape.PointingHandCursor)

            row = QHBoxLayout(card)
            row.setContentsMargins(16, 12, 16, 12)
            row.setSpacing(16)

            text_col = QVBoxLayout()
            text_col.setSpacing(4)

            heading = label(title, bold=True)
            detail = label(description)
            detail.setStyleSheet("color: palette(text);")

            text_col.addWidget(heading)
            text_col.addWidget(detail)

            toggle = SwitchToggle()
            toggle.setChecked(checked)
            toggle.setToolTip("Enable or disable this option")

            row.addLayout(text_col, 1)
            row.addWidget(toggle, 0, Qt.AlignmentFlag.AlignVCenter)

            def sync_state(_checked=None):
                card.setProperty("selected", toggle.isChecked())
                card.style().unpolish(card)
                card.style().polish(card)

            toggle.toggled.connect(sync_state)

            def toggle_card(event):
                if event.button() == Qt.MouseButton.LeftButton:
                    toggle.toggle()
                QFrame.mousePressEvent(card, event)

            card.mousePressEvent = toggle_card

            sync_state()

            return card, toggle

        self.zen_card, self.zen = create_option(
            "Setup Zen live theme reload",
            "Set up live theme reloading if Zen Browser is found "
            "(requires sudo and a download)."
        )

        self.apply_card, self.apply = create_option(
            "Apply a random wallpaper when finished",
            "Programs may close and reopen to apply the theme.",
            checked=True,
        )

        lay.addWidget(self.zen_card)
        lay.addWidget(self.apply_card)
        lay.addStretch()

    def nextId(self):
        return P_SUMMARY

    def answers(self) -> dict:
        return {"APPLY_NOW": yn(self.apply.isChecked())}




class SummaryPage(ScrollPage):
    def __init__(self):
        super().__init__()
        self.setTitle("Ready to install")
        self.setCommitPage(True)
        lay = QVBoxLayout(self.body)
        self.text = QLabel()
        self.text.setWordWrap(True)
        self.text.setTextFormat(Qt.TextFormat.PlainText)
        lay.addWidget(self.text)
        lay.addStretch()

    def initializePage(self):
        w = self.wizard()
        o = w.page(P_OPTIONS)
        e = w.page(P_EXTRAS)
        lines = list(w.page(P_EXISTING).describe())
        src = w.page(P_SOURCE).source_dir()
        lines.append(f"- Wallpapers from: {src}")
        if o.tiles:
            lines.append("- Aspect ratios: " + ", ".join(o.chosen_ratios()))
        if o.nsfw_switch.isChecked():
            lines.append("- NSFW wallpapers included")
        series_line = w.page(P_SERIES).describe()
        if series_line:
            lines.append(series_line)
        if e.zen.isChecked():
            lines.append("- Zen live theme reload (if Zen is found)")
        lines.append("- A random wallpaper is applied at the end" if e.apply.isChecked() else "- No wallpaper is applied at the end")
        self.text.setText("This will run the installer with these choices:\n\n" + "\n".join(lines) +
                          "\n\nMissing packages are installed with your package manager; a dialog will ask for your "
                          "password when it is needed.")
        w.setButtonText(QWizard.WizardButton.CommitButton, "Install")


def _cmd_block(cmd: str) -> str:
    return (
        f"<pre style='background: palette(window); border: 1px solid palette(midlight); "
        f"border-radius: 6px; padding: 8px 10px; margin: 4px 0 12px 0; white-space: pre-wrap;'>"
        f"{html.escape(cmd)}</pre>"
    )


def build_completion_html(action: str, rc: int, env: dict, log_lines: list[str]) -> str:
    """Build a formatted summary inside the GUI using native text/code blocks."""
    cfg = str(CONFIG_DIR)
    walls = str(WALLS_DIR)
    cache = str(HOME / ".cache" / "wallpaper_ratios.cache")
    repo_str = html.escape(str(REPO))

    if rc != 0:
        tail = "\n".join(log_lines[-15:]).strip()
        tail_html = _cmd_block(tail) if tail else ""
        return (
            f"<h3 style='margin: 0 0 6px 0;'>Action stopped (exit code {rc})</h3>"
            f"<p style='margin: 0 0 10px 0;'>The process did not finish cleanly. Click <b>Show log</b> above to inspect the full output.</p>"
            f"{tail_html}"
        )

    if action == "update_scripts":
        return (
            f"<h3 style='margin: 0 0 6px 0;'>Scripts updated</h3>"
            f"<p style='margin: 0 0 10px 0;'>New and changed scripts were copied to <code>{html.escape(cfg)}</code>.</p>"
            f"<p style='margin: 0 0 4px 0;'><b>Open the wallpaper menu</b></p>"
            f"{_cmd_block(f'{cfg}/WallpaperGui.py')}"
            f"<p style='margin: 0;'>If you added or removed wallpapers recently, delete <code>{html.escape(cache)}</code> so ratios refresh.</p>"
        )

    if action == "update_wallpapers":
        return (
            f"<h3 style='margin: 0 0 6px 0;'>Wallpapers synced</h3>"
            f"<p style='margin: 0 0 10px 0;'>Matching aspect ratio folders in <code>{html.escape(walls)}</code> were synced and the ratio cache was cleared.</p>"
            f"<p style='margin: 0 0 4px 0;'><b>Open the wallpaper menu</b></p>"
            f"{_cmd_block(f'{cfg}/WallpaperGui.py')}"
        )

    if action == "thumbnails":
        return (
            f"<h3 style='margin: 0 0 6px 0;'>Thumbnail watcher installed</h3>"
            f"<p style='margin: 0;'><code>wallpaper-thumbnails.path</code> is enabled and will generate thumbnails automatically when wallpapers change.</p>"
        )

    if action == "zen":
        return (
            f"<h3 style='margin: 0 0 6px 0;'>Zen Browser live theme reload configured</h3>"
            f"<p style='margin: 0;'>Zen Browser will automatically reload theme updates when wallpapers are applied.</p>"
        )

    nsfw_on = env.get("WC_ANSWER_NSFW") == "y"
    use_xrandr = any("Updating Xrandr scripts" in ln for ln in log_lines)
    custom_walls = any("No ./wallpapers folder found" not in ln for ln in log_lines) and (REPO_WALLS.exists() or REPO_WALLS.is_symlink())

    if use_xrandr:
        menu_cmd = f"{cfg}/WallpaperGui.py"
        random_cmd = f"{cfg}/WallpaperApplicatorXrandr.sh random"
        auto_cmd = f"{cfg}/WallpaperRandomAutoXrandr.sh"
        sfw_cmd = f"{cfg}/WallpaperApplicatorXrandr.sh random sfw"
        nsfw_cmd = f"{cfg}/WallpaperApplicatorXrandr.sh random nsfw"
        auto_sfw = f"{cfg}/WallpaperRandomAutoXrandr.sh sfw"
        auto_nsfw = f"{cfg}/WallpaperRandomAutoXrandr.sh nsfw"
    else:
        menu_cmd = f"{cfg}/WallpaperGui.py"
        random_cmd = f"{cfg}/WallpaperApplication.sh random"
        auto_cmd = f"{cfg}/WallpaperRandomAuto.sh"
        sfw_cmd = f"{cfg}/WallpaperApplicator.sh random sfw"
        nsfw_cmd = f"{cfg}/WallpaperApplicator.sh random nsfw"
        auto_sfw = f"{cfg}/WallpaperRandomAuto.sh sfw"
        auto_nsfw = f"{cfg}/WallpaperRandomAuto.sh nsfw"

    parts = [
        "<h3 style='margin: 0 0 6px 0;'>Installation complete!</h3>",
        "<p style='margin: 0 0 12px 0;'>Wallpapers are applied across connected displays at their matching aspect ratio, and dominant colors are sent to supported OpenRGB devices automatically.</p>",
        "<p style='margin: 0 0 4px 0;'><b>Open the wallpaper menu</b></p>",
        _cmd_block(menu_cmd),
        "<p style='margin: 0 0 4px 0;'><b>Apply a random wallpaper or start auto-rotation (every 30 minutes)</b></p>",
        _cmd_block(f"{random_cmd}\n{auto_cmd}"),
    ]

    if nsfw_on:
        parts.extend([
            "<p style='margin: 0 0 4px 0;'><b>SFW and NSFW commands</b></p>",
            _cmd_block(f"{sfw_cmd}\n{nsfw_cmd}\n{auto_sfw}\n{auto_nsfw}"),
        ])

    if not custom_walls:
        parts.append(
            f"<p style='margin: 0 0 10px 0;'><b>Adding wallpapers:</b> Place images into aspect-ratio folders (such as <code>16-9</code>, <code>21-9</code>) under <code>{html.escape(walls)}</code>.</p>"
        )

    parts.extend([
        "<p style='margin: 0 0 4px 0;'><b>Thumbnail watcher & future updates</b></p>",
        _cmd_block(
            f"cd {repo_str} && ./Install-Linux.sh --thumbnails\n"
            f"cd {repo_str} && ./Install-Linux.sh --update-scripts\n"
            f"cd {repo_str} && ./Install-Linux.sh --update-wallpapers"
        ),
        f"<p style='margin: 0;'>The first run builds an aspect ratio cache; if you add or remove wallpapers later, delete <code>{html.escape(cache)}</code> so changes are picked up.</p>",
    ])
    return "".join(parts)


class RunPage(QWizardPage):
    def __init__(self):
        super().__init__()
        self.setTitle("Working")
        self.done = False
        self.runner = None
        self._log_lines = []
        self._run_env = {}
        self._run_action = "install"

        lay = QVBoxLayout(self)
        lay.setSpacing(8)

        header = QHBoxLayout()
        self.status = label("Starting...", bold=True)
        self.toggle_log_btn = QPushButton("Show log")
        self.toggle_log_btn.setCheckable(True)
        self.toggle_log_btn.setVisible(False)
        self.toggle_log_btn.toggled.connect(self._on_toggle_log)
        header.addWidget(self.status, 1)
        header.addWidget(self.toggle_log_btn)
        lay.addLayout(header)

        self.bar = QProgressBar()
        self.bar.setRange(0, 0)
        lay.addWidget(self.bar)

        self.summary_card = QTextBrowser()
        self.summary_card.setObjectName("CompletionCard")
        self.summary_card.setOpenExternalLinks(False)
        self.summary_card.setVisible(False)
        lay.addWidget(self.summary_card, 1)

        mono = QFontDatabase.systemFont(QFontDatabase.SystemFont.FixedFont)
        self.log = QPlainTextEdit()
        self.log.setReadOnly(True)
        self.log.setFont(mono)
        self.log.setMaximumBlockCount(5000)
        lay.addWidget(self.log, 1)

        self.liveline = QLabel()                    # the line still being written: progress bars, prompts
        self.liveline.setFont(mono)
        self.liveline.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        lay.addWidget(self.liveline)

    def _on_toggle_log(self, checked: bool):
        self.log.setVisible(checked)
        self.summary_card.setVisible(not checked)
        self.toggle_log_btn.setText("Hide log" if checked else "Show log")

    def isComplete(self):
        return self.done

    def initializePage(self):
        w = self.wizard()
        self.setSubTitle(w.run_title())
        self.done = False
        self._log_lines = []
        self._run_action = w.action()
        self._run_env = w.run_env()

        self.log.clear()
        self.log.setVisible(True)
        self.summary_card.clear()
        self.summary_card.setVisible(False)
        self.toggle_log_btn.setChecked(False)
        self.toggle_log_btn.setVisible(False)
        self.liveline.clear()
        self.bar.setRange(0, 0)
        self.status.setText("Starting...")

        env = dict(os.environ, TERM="xterm-256color", **self._run_env)
        self.runner = PtyRunner(["bash", str(INSTALLER), *w.run_args()], env, str(REPO), self)
        self.runner.output.connect(self._output)
        self.runner.prompt.connect(self._prompt)
        self.runner.finished.connect(self._finished)
        self.runner.start()

    def _output(self, lines, live):
        for ln in lines:
            self._log_lines.append(ln)
            self.log.appendPlainText(ln)
        self.liveline.setText(live)
        m = re.search(r"(\d{1,3})%", live)
        if m:
            self.bar.setRange(0, 100)
            self.bar.setValue(min(100, int(m.group(1))))
        elif lines:
            self.bar.setRange(0, 0)                 # a new step started: back to "busy"
        text = (lines[-1] if lines else live).strip()
        if text and not re.search(r"[█░]", text):
            self.status.setText(text[:110])

    def _prompt(self, kind, text):
        if kind == "password":
            pw, ok = QInputDialog.getText(self, "Password needed", text, QLineEdit.EchoMode.Password)
            if not ok:
                self.runner.cancel()
                return
            self.runner.reply(pw, "password")
        elif kind == "yesno":
            default_yes = bool(re.search(r"\[Y/n\]", text))
            btns = QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No
            r = QMessageBox.question(self, "The installer asks", text, btns,
                                     QMessageBox.StandardButton.Yes if default_yes else QMessageBox.StandardButton.No)
            self.runner.reply("y" if r == QMessageBox.StandardButton.Yes else "n", "yesno")
        else:
            ans, ok = QInputDialog.getText(self, "The installer asks", text)
            if not ok:
                self.runner.cancel()
                return
            self.runner.reply(ans, "text")

    def _finished(self, rc):
        self.done = True
        self.bar.setRange(0, 100)
        self.bar.setValue(100 if rc == 0 else self.bar.value())
        self.liveline.clear()

        if rc == 0:
            self.status.setText("Done.")
            self.setTitle("Finished")
        else:
            self.status.setText(f"The installer stopped with exit code {rc} - see the log above.")
            self.setTitle("Something went wrong")

        self.summary_card.setHtml(build_completion_html(self._run_action, rc, self._run_env, self._log_lines))
        self.summary_card.setVisible(True)
        self.log.setVisible(False)
        self.toggle_log_btn.setVisible(True)
        self.toggle_log_btn.setText("Show log")

        w = self.wizard()
        w.button(QWizard.WizardButton.CancelButton).setEnabled(False)
        self.completeChanged.emit()


PALETTE_STYLESHEET = """
QFrame#StatusBanner, QFrame#DetectedBox {
    border: 1px solid palette(midlight);
    border-radius: 8px;
    background: palette(base);
    color: palette(windowText);
}
QFrame#ActionCard, QFrame#RatioTile, QFrame#SeriesTile, QFrame#CharTile {
    border: 1px solid palette(midlight);
    border-radius: 8px;
    background: palette(base);
    color: palette(windowText);
}
QFrame#ActionCard:hover:!disabled, QFrame#RatioTile:hover, QFrame#SeriesTile:hover, QFrame#CharTile:hover {
    border: 1px solid palette(highlight);
}
QFrame#ActionCard[selected="true"], QFrame#RatioTile[selected="true"], QFrame#SeriesTile[selected="true"], QFrame#CharTile[selected="true"] {
    border: 2px solid palette(highlight);
}
QFrame#CharPanel {
    border: 1px dashed palette(mid);
    border-radius: 8px;
    background: palette(window);
}
QTextBrowser#CompletionCard {
    border: 1px solid palette(midlight);
    border-radius: 8px;
    background: palette(base);
    color: palette(text);
    padding: 12px;
}
"""


class InstallerWizard(QWizard):
    def __init__(self):
        super().__init__()
        self.requested_action = requested_action(sys.argv[1:])
        self.setWindowTitle("WallpaperChanger installer")
        self.setWizardStyle(QWizard.WizardStyle.ModernStyle)
        self.setOption(QWizard.WizardOption.NoBackButtonOnLastPage, True)
        self.setStyleSheet(PALETTE_STYLESHEET)
        self.setMinimumSize(420, 320)
        screen = QApplication.primaryScreen().availableGeometry()
        self.resize(min(780, screen.width() - 40), min(600, screen.height() - 80))
        self.setPage(P_START, StartPage())
        self.setPage(P_EXISTING, ExistingPage())
        self.setPage(P_SOURCE, SourcePage())
        self.setPage(P_OPTIONS, OptionsPage())
        self.setPage(P_SERIES, SeriesPage())
        self.setPage(P_EXTRAS, ExtrasPage())
        self.setPage(P_SUMMARY, SummaryPage())
        self.setPage(P_RUN, RunPage())

    def has_repo_wallpapers(self):
        return REPO_WALLS.exists() or REPO_WALLS.is_symlink()

    def needs_existing_page(self):
        return CONFIG_DIR.is_dir() or WALLS_DIR.is_dir() or not PICTURES.is_dir()

    def action(self):
        return self.page(P_START).action()

    def run_title(self):
        return next(t for k, t, _d, _f in ACTIONS if k == self.action())

    def run_args(self):
        return [next(f for k, _t, _d, f in ACTIONS if k == self.action()) or "--install"]

    def run_env(self) -> dict:
        if self.action() != "install":
            return {}
        a = {"CLONE_OFFER": "n"}
        a.update(self.page(P_EXISTING).answers() if self.needs_existing_page() else {})
        a.update(self.page(P_OPTIONS).answers())
        a.update(self.page(P_SERIES).answers())
        a.update(self.page(P_EXTRAS).answers())
        env = {f"WC_ANSWER_{k}": v for k, v in a.items()}
        env["ZEN_HOTRELOAD_AUTO"] = "yes" if self.page(P_EXTRAS).zen.isChecked() else "no"
        return env

    def reject(self):
        r = self.page(P_RUN).runner
        if r and r.proc and r.proc.poll() is None:
            if QMessageBox.question(self, "Cancel", "Stop the installation?") != QMessageBox.StandardButton.Yes:
                return
            r.cancel()
        super().reject()


def main():
    app = QApplication(sys.argv)
    wiz = InstallerWizard()
    wiz.show()
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())