# The file that keeps your own slip rates between runs (slips.json in the keyboard's folder, while learning is on): a few
# hundred counts and the file's version, nothing else.
import json
import os
import sys
import time
VERSION = 2
WRITE_EVERY = 60.0
FOLDER = os.environ.get('NAIMER_SUPPORT') or os.path.join('~', 'Library', 'Application Support', 'Naimer Keyboard')

def refusal(path):
    if not path:
        return 'no file'
    if sys.platform != 'darwin' and (not os.environ.get('NAIMER_SUPPORT')):
        return 'not macOS'
    where = os.path.realpath(os.path.dirname(os.path.abspath(os.path.expanduser(path))))
    if where != os.path.realpath(os.path.expanduser(FOLDER)):
        return "not in the app's folder"
    return None

class Counts:
    median = None

    def __init__(self, path, now=time.monotonic):
        self.path = os.path.expanduser(path or '')
        self.why = refusal(self.path)
        self.now = now
        self.online = None
        self.online_dump = None
        self.words, self.slips, self.pairs, self.gaps = ({}, {}, {}, 0)
        self.dirty, self.saved_at = (False, now())
        if self.why is None:
            self._load()

    def _load(self):
        try:
            with open(self.path, encoding='utf-8') as f:
                d = json.load(f)
            if d.get('version') == VERSION and isinstance(d.get('online'), dict):
                self.online = d['online']
        except Exception:
            pass

    def dump(self):
        out = {'version': VERSION}
        on = self.online
        if self.online_dump is not None:
            try:
                on = self.online_dump()
            except Exception:
                pass
        if on is not None:
            out['online'] = on
        return out

    def save(self, force=False):
        if self.why is not None or not self.dirty or (not force and self.now() - self.saved_at < WRITE_EVERY):
            return False
        try:
            os.makedirs(os.path.dirname(os.path.abspath(self.path)), mode=448, exist_ok=True)
            tmp = self.path + '.tmp'
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 384)
            with os.fdopen(fd, 'w', encoding='utf-8') as f:
                json.dump(self.dump(), f, separators=(',', ':'))
            os.chmod(tmp, 384)
            os.replace(tmp, self.path)
            self.dirty, self.saved_at = (False, self.now())
            return True
        except Exception:
            return False

    def step(self, old, new, t):
        return None

    def end(self, t):
        return None

    def line(self, retyped, words):
        return None

    def bucket(self, g):
        return 'x'

    def _gap(self, a, b):
        return None
from homerow import hands as _HD
from homerow import keymap as _KM
ALL = getattr(_KM, 'HAND', '') == 'all'
HOME = _KM.HOME_KEYS if ALL else 'asetgynioh'
COL = {k: i for i, k in enumerate(HOME)}
_NEXT = {COL[a]: frozenset((COL[b] for b in bs)) for a, bs in _HD.neighbours(HOME).items()} if ALL else None

def name(c):
    return chr(48 + c)

def beside(a, b):
    return abs(a - b) == 1 if _NEXT is None else b in _NEXT[a]

def one_slip(typed, meant):
    n, m = (len(typed), len(meant))
    if n == m:
        d = [i for i in range(n) if typed[i] != meant[i]]
        if len(d) == 1:
            i = d[0]
            a, b = (COL.get(meant[i]), COL.get(typed[i]))
            if a is None or b is None:
                return None
            return ('near' if beside(a, b) else 'far', a, b, i)
        if len(d) == 2 and d[1] == d[0] + 1 and (typed[d[0]] == meant[d[1]]) and (typed[d[1]] == meant[d[0]]):
            i = d[0]
            a, b = (COL.get(meant[i]), COL.get(meant[i + 1]))
            if a is None or b is None:
                return None
            return ('swapped', a, b, i)
        return None
    if n == m + 1:
        best = None
        for i in range(n):
            if typed[:i] + typed[i + 1:] != meant:
                continue
            b = COL.get(typed[i])
            if b is None:
                return None
            nb = [COL.get(typed[j]) for j in (i - 1, i + 1) if 0 <= j < n]
            if b in nb:
                k = ('doubled', 0)
            elif any((x is not None and beside(x, b) for x in nb)):
                k = ('stray', 1)
            else:
                k = ('strayfar', 2)
            if best is None or k[1] < best[0]:
                best = (k[1], k[0], i, b)
        return None if best is None else (best[1], '-', best[3], best[2])
    if m == n + 1:
        best = None
        for i in range(m):
            if meant[:i] + meant[i + 1:] != typed:
                continue
            a = COL.get(meant[i])
            if a is None:
                return None
            two = i and meant[i - 1] == meant[i] or (i + 1 < m and meant[i + 1] == meant[i])
            k = ('double', 0) if two else ('missed', 1)
            if best is None or k[1] < best[0]:
                best = (k[1], k[0], i, a)
        if best is None:
            return None
        return (best[1], best[3], '-', best[2])
    return None

def enabled():
    p = os.environ.get('HOMEROW_SLIPS_FILE', '')
    if not p or '--final-worker' in sys.argv:
        return None
    return p
