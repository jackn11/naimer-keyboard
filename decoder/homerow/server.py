# The decoder process: reads one JSON request a line from the app on stdin and answers each on stdout.
# It has no port and opens no file but the model, the lists and what it learns (record.py).
"""Naimer Keyboard decoder."""
import argparse
import bisect
import copy
import gc
import importlib
import inspect
import json
import os
import re
import select
import sys
import time

def _read_settings():
    path = os.environ.get('HOMEROW_SETTINGS') or os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'settings.env')
    try:
        with open(path, encoding='utf-8') as f:
            lines = f.read().splitlines()
    except (OSError, ValueError):
        return {}
    applied = {}
    for line in lines:
        name, eq, value = line.strip().partition('=')
        name = name.strip()
        if eq and re.fullmatch('HOMEROW_[A-Z0-9_]+', name) and (name not in ('HOMEROW_SETTINGS', 'HOMEROW_ROOT')) and (name not in os.environ):
            os.environ[name] = applied[name] = value.strip()
    return applied
SETTINGS = _read_settings()
DECODER = 'sent'
CONTEXT_CHARS = 80
SENTENCE_REACH = 3
SLIP_MAX_KEYS = 40
SLIP_MAX_LENGTH = 2
SLIP_MAX_DISTANCE = 2
SHIFT_SLIPS = 2
MARK_SLIPS = 3
RECENT_MAX = 300
FILES_MAX, FILE_NAME_CHARS = (200, 255)
PRELOAD = os.environ.get('HOMEROW_PRELOAD', '1') not in ('', '0')
PAUSE_WORD = os.environ.get('HOMEROW_SENT_PAUSE', '0') not in ('', '0')
POLL_MS = float(os.environ.get('HOMEROW_SENT_POLL_MS', '0') or 0)

class Slept:
    GAP = 30.0

    def __init__(self, wall=time.time, mono=time.monotonic):
        self.wall, self.mono = (wall, mono)
        self.at = (wall(), mono())

    def look(self):
        w, m = (self.wall(), self.mono())
        (w0, m0), self.at = (self.at, (w, m))
        return w - w0 - (m - m0) > self.GAP
SLEEP_LOOK_S = 2.0
SLEPT = Slept()
ENTER_AS_SHOWN = os.environ.get('HOMEROW_ENTER_AS_SHOWN', '0') not in ('', '0')
RUN_NEXT = os.environ.get('HOMEROW_RUN_NEXT', '') not in ('', '0')
RUN_NEXT_MAX = max(1, int(os.environ.get('HOMEROW_RUN_NEXT_MAX') or 6))
NOT_READY = 4
ABBREVIATIONS = {'e.g', 'i.e', 'mr', 'mrs', 'ms', 'dr', 'vs', 'st', 'jr', 'sr', 'etc', 'approx', 'a.m', 'p.m', 'u.s', 'fig', 'no'}
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)
from homerow import split as SPL
from homerow.keymap import CANDIDATES, COLUMNS, HOME_KEYS, KEY_OF, SHIFTED, encode
from homerow import keymap as _keymap
from homerow import hands as _hands
PUT_IN = frozenset("'") if getattr(_keymap, 'HAND', '') else frozenset()
ONE_HAND = getattr(_keymap, 'HAND', '') in ('left', 'right') and _keymap.HAND_ROWS == 'all'
from homerow import handrun as HR
SHIFT_OF = {base: s for s, base in _hands.SHIFTED.items()}
UNSHIFTED = {k: ''.join((c for c in cands if not (c.isupper() or c in SHIFTED))) for k, cands in CANDIDATES.items()}
SHIFT_SET = {k: ''.join((c for c in cands if c.isupper() or c in SHIFTED)) for k, cands in CANDIDATES.items()}

def unshifted(c):
    if c in SHIFTED:
        return SHIFTED[c]
    low = c.lower()
    return low if len(low) == 1 else c

def by_shift(c):
    return c in _hands.SHIFTED or c != unshifted(c)

def with_unshifted(typed, fixed):
    out = dict(fixed)
    for i, k in enumerate(typed):
        if i not in out and k in UNSHIFTED:
            out[i] = UNSHIFTED[k]
    return out
_TOKEN = re.compile('[ \\n]+|[^ \\n]+')

def shift(c):
    if c in SHIFT_OF:
        return SHIFT_OF[c]
    up = c.upper()
    return up if len(up) == 1 else c

def pick(c, allowed):
    if len(allowed) == 1:
        return allowed
    if c in allowed:
        return c
    s = shift(c)
    return s if s in allowed else allowed[0]

def clean(typed, text, fixed):
    out = list(text) if isinstance(text, str) and len(text) == len(typed) else list(typed)
    for i, k in enumerate(typed):
        if i in fixed:
            out[i] = pick(out[i], fixed[i])
        elif k in CANDIDATES:
            if out[i] not in CANDIDATES[k]:
                out[i] = k
        else:
            out[i] = k
    return ''.join(out)

def parse_fixed(raw, typed):
    fixed = {}
    for k, v in (raw or {}).items():
        i = int(k)
        if not 0 <= i < len(typed) or not isinstance(v, str) or (not v):
            continue
        if len(v) == 1:
            fixed[i] = v
            continue
        key = typed[i]
        ok = ''.join((c for c in dict.fromkeys(v) if (c in CANDIDATES[key] if key in CANDIDATES else c == key)))
        if ok:
            fixed[i] = ok
    return fixed

def single_only(fixed):
    return {i: v for i, v in fixed.items() if len(v) == 1}

def tokens(s):
    return [(m.start(), m.group(), m.group()[0] in ' \n') for m in _TOKEN.finditer(s)]

def paired(t_tok, x_tok):
    if len(x_tok) <= len(t_tok):
        return x_tok
    c = SPL.counts([w for _, w, sp in t_tok if not sp], [w for _, w, sp in x_tok if not sp])
    if c is None:
        return x_tok
    out, i, c = ([], 0, iter(c))
    while i < len(x_tok):
        m = 1 if x_tok[i][2] else 2 * next(c) - 1
        out.append((x_tok[i][0], ''.join((t for _, t, _ in x_tok[i:i + m])), x_tok[i][2]))
        i += m
    return out

def same_spaces(a, b):
    return len(a) == len(b) and all((sa == sb and (not sa or ta == tb) for (_, ta, sa), (_, tb, sb) in zip(a, b)))

def distance(a, b, limit):
    if abs(len(a) - len(b)) > limit:
        return limit + 1
    before, prev = (None, list(range(len(b) + 1)))
    for i in range(1, len(a) + 1):
        cur = [i] + [0] * len(b)
        for j in range(1, len(b) + 1):
            v = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] != b[j - 1]))
            if i > 1 and j > 1 and (a[i - 1] == b[j - 2]) and (a[i - 2] == b[j - 1]):
                v = min(v, before[j - 2] + 1)
            cur[j] = v
        if min(cur) > limit and min(prev) >= limit:
            return limit + 1
        before, prev = (prev, cur)
    return prev[-1]

def key_for_key(typed_w, text_w, fixed_w):
    if len(text_w) != len(typed_w):
        return False
    for i, (k, c) in enumerate(zip(typed_w, text_w)):
        allowed = fixed_w.get(i)
        if allowed is None:
            allowed = CANDIDATES.get(k, k)
        if c not in allowed:
            return False
    return True

def shift_first(fixed_w, exact, key=None):
    if not exact or len(fixed_w) != 1:
        return False
    a = fixed_w.get(0)
    return a is not None and (len(a) > 1 or (key is not None and a == SHIFT_SET.get(key))) and all(map(by_shift, a))

def hand_line():
    hand = getattr(_keymap, 'HAND', '') or ''
    if not hand:
        return None
    S = sys.modules.get('homerow.sentence.search')
    tab = getattr(S, 'TAB', None) if S is not None else None
    own = tab is not None and str(getattr(tab, 'T', {}).get('version', '')).startswith('aalto-raw-fit-1-%s ' % hand)
    return {'hand': hand, 'keys': ''.join(HOME_KEYS), 'slip_tables': 'own' if own else 'off', 'slip_counts': 'on' if os.environ.get('HOMEROW_SLIPS_FILE', '') else 'off', 'online': 'off' if os.environ.get('HOMEROW_SLIPS_ONLINE', '') in ('', '0') else 'on'}

def slip_reading(typed_w, text_w, fixed_w, continues, exact=False):
    return (not fixed_w or shift_first(fixed_w, exact, typed_w[:1] or None)) and (not continues) and (len(typed_w) <= SLIP_MAX_KEYS) and (abs(len(text_w) - len(typed_w)) <= SLIP_MAX_LENGTH) and bool(text_w) and all((c in KEY_OF or c in typed_w or c in PUT_IN for c in text_w)) and (distance(encode(text_w), typed_w, SLIP_MAX_DISTANCE) <= SLIP_MAX_DISTANCE)

def is_mark(a):
    return len(a) == 1 and a == unshifted(a) and (not a.isalnum())

def kept_entry(a, marks=False):
    return all(map(by_shift, a)) or (marks and is_mark(a))

def shift_slip(typed_w, text_w, fixed_w, continues, marks=False):
    n, m, most = (len(typed_w), len(text_w), SLIP_MAX_DISTANCE)
    if not fixed_w or continues or n > SLIP_MAX_KEYS or (abs(m - n) > SLIP_MAX_LENGTH) or (not all((kept_entry(a, marks) for a in fixed_w.values()))) or (len(fixed_w) == n and all((len(a) == 1 for a in fixed_w.values()))) or (not all((c in KEY_OF or c in typed_w for c in text_w))):
        return False
    lone = marks and len(fixed_w) > 1 and (len(fixed_w.get(0, '')) > 1 or (ONE_HAND and fixed_w.get(0) == SHIFT_SET.get(typed_w[0]))) and all(map(by_shift, fixed_w[0])) and all((is_mark(a) for i, a in fixed_w.items() if i)) and (text_w[0] != unshifted(text_w[0]))
    if lone:
        fixed_w = {i: a for i, a in fixed_w.items() if i}
    keys = encode(text_w)
    plain = [c == unshifted(c) or c in typed_w or (lone and (not j)) for j, c in enumerate(text_w)]
    prev, row = (None, None)
    for i in range(n + 1):
        cur = [most + 1] * (m + 1)
        shift = fixed_w.get(i - 1)
        for j in range(m + 1):
            v = most + 1 if i or j else 0
            if i and j:
                if shift is not None:
                    v = row[j - 1] if text_w[j - 1] in shift else v
                elif plain[j - 1]:
                    v = row[j - 1] + (keys[j - 1] != typed_w[i - 1])
            if j and plain[j - 1]:
                v = min(v, cur[j - 1] + 1)
            if i and shift is None:
                v = min(v, row[j] + 1)
                if i > 1 and j > 1 and (i - 2 not in fixed_w) and plain[j - 1] and plain[j - 2] and (keys[j - 1] == typed_w[i - 2]) and (keys[j - 2] == typed_w[i - 1]):
                    v = min(v, prev[j - 2] + 1)
            cur[j] = v
        prev, row = (row, cur)
    return row[m] <= most

def shift_ok(typed_w, text_w, fixed_w, key_for_key_w):
    if key_for_key_w:
        return all((c == unshifted(c) for i, (k, c) in enumerate(zip(typed_w, text_w)) if k in UNSHIFTED and i not in fixed_w))
    if fixed_w:
        if not (text_w and text_w[0] != unshifted(text_w[0])):
            return False
        text_w = text_w[1:]
    return all((c == unshifted(c) or c in typed_w for c in text_w))

def word_ok(typed_w, text_w, fixed_w, slips, continues, exact=False, split=False):
    if key_for_key(typed_w, text_w, fixed_w):
        return not exact or shift_ok(typed_w, text_w, fixed_w, True)
    if ' ' in text_w:
        i = SPL.split_at(typed_w, text_w) if split and slips and (not continues) else None
        return i is not None and word_ok(typed_w, text_w[:i] + text_w[i + 1:], fixed_w, False, False, exact)
    return bool(slips and (slip_reading(typed_w, text_w, fixed_w, continues, exact) and (not exact or shift_ok(typed_w, text_w, fixed_w, False)) or (exact in (SHIFT_SLIPS, MARK_SLIPS) and shift_slip(typed_w, text_w, fixed_w, continues, exact == MARK_SLIPS))))

def held(typed_w, text_w, fixed_w, exact):
    out = clean(typed_w, text_w, fixed_w)
    if exact:
        out = ''.join((unshifted(c) if k in UNSHIFTED and i not in fixed_w else c for i, (k, c) in enumerate(zip(typed_w, out))))
    return out

def _local(fixed, a, b):
    return {i - a: v for i, v in fixed.items() if a <= i < b}

def check(typed, text, fixed, slips, continues, plain=None, exact=False, split=False, free=None):
    t_tok = tokens(typed)
    x_tok = tokens(text) if isinstance(text, str) else None
    if split and slips and (x_tok is not None):
        x_tok = paired(t_tok, x_tok)
    if x_tok is None or not same_spaces(t_tok, x_tok):
        if plain is not None:
            return check(typed, plain(), fixed, False, continues, exact=exact)
        return held(typed, text, fixed, exact)
    out = []
    other = None
    items = sorted(fixed.items()) if fixed else []
    at = [i for i, _ in items]
    for j, ((a, tw, space), (_, xw, _)) in enumerate(zip(t_tok, x_tok)):
        if space:
            out.append(tw)
            continue
        fw = {i - a: v for i, v in items[bisect.bisect_left(at, a):bisect.bisect_left(at, a + len(tw))]}
        if not (free and free(a, a + len(tw))) and (not word_ok(tw, xw, fw, slips, continues and a == 0, exact, split)):
            if plain is not None:
                if other is None:
                    p = plain()
                    p_tok = tokens(p) if isinstance(p, str) else None
                    other = p_tok if p_tok is not None and same_spaces(t_tok, p_tok) else []
                if other:
                    xw = other[j][1]
            xw = xw if word_ok(tw, xw, fw, False, True, exact) else held(tw, xw, fw, exact)
        out.append(xw)
    return ''.join(out)
UP = str.maketrans('abcdefghijklmnopqrstuvwxyz', 'ABCDEFGHIJKLMNOPQRSTUVWXYZ')
LOW = str.maketrans('ABCDEFGHIJKLMNOPQRSTUVWXYZ', 'abcdefghijklmnopqrstuvwxyz')

def caps_set(k):
    return {c.upper() for c in UNSHIFTED[k]}

def caps_both(fixed, caps, columns, full):
    for i in caps or ():
        sent = {c.upper() for c in columns(i)}
        if set(fixed.get(i, '')) == sent != full(i):
            fixed[i] += ''.join(sorted(full(i) - sent))
    return fixed

def uncapped(r, shade=None):
    ctx = r.context
    if shade is not None and shade[0] == r.run:
        n = len(ctx) if shade[1].startswith(ctx) else len(shade[1]) if ctx.startswith(shade[1]) else 0
        ctx = shade[2][:n] + ctx[n:]
    fixed, U, W = (dict(r.fixed), set(), set(r.caps or ()))
    for a, w, sp in tokens(r.typed) if W else ():
        for i in range(a, a + len(w)) if not sp and (not W.isdisjoint(range(a, a + len(w)))) else ():
            v = fixed.get(i)
            if i in W and (v is None or set(v) == caps_set(r.typed[i])):
                fixed.pop(i, None)
                U.add(i)
            elif v is not None and len(v) == 1 and ('A' <= v <= 'Z'):
                fixed[i] = v.lower()
                U.add(i)
                W.add(i)
    if ctx == r.context and (not W):
        return (r, U, W)
    u = copy.copy(r)
    u.context, u.fixed, u.caps = (ctx, fixed, None)
    return (u, U, W)

def recase(typed, text, U, W, table, at=0):
    if not U or not isinstance(text, str):
        return text
    t_tok = tokens(typed)
    x_tok = paired(t_tok, tokens(text))
    if not same_spaces(t_tok, x_tok):
        return text
    out = []
    for (a, tw, sp), (_, xw, _) in zip(t_tok, x_tok):
        a += at
        if not sp and len(xw) == len(tw):
            xw = ''.join((c.translate(table) if a + j in U else c for j, c in enumerate(xw)))
        elif not sp and all((a + j in W for j, k in enumerate(tw) if k in HOME_KEYS)):
            xw = xw.translate(table)
        out.append(xw)
    return ''.join(out)

def caps_free(r, a, b):
    return bool(r.caps_slips and r.exact_shift and r.caps) and (not (r.continues and a == 0)) and all((i in r.caps and set(r.fixed.get(i, '')) == caps_set(r.typed[i]) for i in range(a, b)))

def _sentence_start(context, i):
    j = i
    while j > 0 and context[j - 1].isspace():
        j -= 1
    if j == 0:
        return True
    k = j
    while k > 0 and context[k - 1] in '"\')]}':
        k -= 1
    if k == 0 or context[k - 1] not in '.?!':
        return False
    if context[k - 1] == '.':
        w = k - 1
        while w > 0 and (not context[w - 1].isspace()):
            w -= 1
        if context[w:k - 1].strip('"\'([{').lower() in ABBREVIATIONS:
            return False
    return True

def context_window(context, n):
    if len(context) <= n:
        return context
    lo = len(context) - n
    starts = [i for i in range(lo, len(context)) if context[i - 1].isspace() and (not context[i].isspace())]
    for i in starts:
        if _sentence_start(context, i):
            return context[i:]
    for i in range(lo - 1, max(0, len(context) - SENTENCE_REACH * n) - 1, -1):
        if (i == 0 or context[i - 1].isspace()) and (not context[i].isspace()) and _sentence_start(context, i):
            return context[i:]
    if starts:
        return context[starts[0]:]
    if context[-1].isspace():
        return ''
    i = len(context)
    while i > 0 and (not context[i - 1].isspace()):
        i -= 1
    return context[i:]

class Request:
    gaps = None

    def __init__(self, req, recent):
        typed = req['typed']
        if not isinstance(typed, str):
            raise TypeError
        context = req.get('context') or ''
        if not isinstance(context, str):
            raise TypeError
        run = req.get('run')
        if run is not None and (isinstance(run, bool) or not isinstance(run, int)):
            raise TypeError
        self.req = req
        self.typed = typed
        self.context = context
        self.fixed = parse_fixed(req.get('fixed'), typed)
        self.live = bool(req.get('live'))
        self.slips = bool(req.get('slips'))
        self.exact_shift = bool(req.get('exact_shift'))
        if self.exact_shift and req.get('shift_slips'):
            self.exact_shift = MARK_SLIPS if req.get('mark_slips') else SHIFT_SLIPS
        self.split = bool(req.get('split'))
        kind = req.get('context_kind')
        self.context_kind = kind if isinstance(kind, str) else None
        app = req.get('context_app')
        self.context_app = app if isinstance(app, str) else None
        self.caps = caps_positions(req.get('caps'), typed)
        caps_both(self.fixed, self.caps, lambda i: COLUMNS[typed[i]], lambda i: caps_set(typed[i]))
        self.caps_slips = bool(req.get('caps_slips'))
        self.against = against_spans(req.get('against'), typed)
        self.pause_line, self.pause_shown = (req.get('pause_line') is True, req.get('pause_shown') is True)
        t = req.get('key_t')
        self.key_t = float(t) if isinstance(t, (int, float)) and (not isinstance(t, bool)) else None
        self.run = run
        self.recent = recent
        self.continues = bool(context) and (not context[-1].isspace()) and (typed[:1] not in ('', ' ', '\n'))
        self.marks = self.T = self.M = None
        rs = HR.runs(req.get('hands'), typed)
        if rs:
            self.marks, self.M = (HR.marks(rs), HR.maps())
            self.T = self.M.to_names(typed, self.marks)
            self.fixed = HR.parse_fixed(req.get('fixed'), self.T, self.M)
            self.caps = HR.caps_positions(req.get('caps'), self.T, self.M)
            caps_both(self.fixed, self.caps, lambda i: self.M.COLUMNS[self.T[i]], lambda i: HR.caps_set(self.T[i], self.M))
AGAINST_MAX = 16
FROZEN_PROBE = 60

def against_spans(against, typed):
    if not isinstance(against, list):
        return None
    out = []
    for a in against[:AGAINST_MAX]:
        if not (isinstance(a, list) and len(a) == 3):
            continue
        s, e, t = a
        if isinstance(s, int) and isinstance(e, int) and (not isinstance(s, bool)) and (not isinstance(e, bool)) and (0 <= s < e <= len(typed)) and isinstance(t, str) and t and (not any((c in t for c in ' \n'))):
            out.append((s, e, t))
    return out or None

def caps_positions(caps, typed):
    if not isinstance(caps, list) or not all((isinstance(i, int) and (not isinstance(i, bool)) for i in caps)):
        return None
    out = sorted({i for i in caps if 0 <= i < len(typed) and typed[i] in HOME_KEYS})
    return out or None

class Presses:
    TOGETHER, MOST = (0.03, 10)

    def __init__(self, run=None):
        self.run, self.keys, self.gaps, self.t, self.fast = (run, '', [], None, 0)
        self.at, self.off = (0, None)

    @staticmethod
    def _fit(a, b):
        p = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
        a, b = (a[p:][::-1], b[p:][::-1])
        return (p, next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b))))

    def beside(self, req, new=True):
        typed, run, t, off = (req.get(k) for k in ('typed', 'run', 'key_t', 'run_offset'))
        if not isinstance(typed, str) or run is None or (not new and run != self.run):
            return None
        if run != self.run:
            self.__init__(run)
        number = lambda x, least: isinstance(x, (int, float)) and (not isinstance(x, bool)) and (x >= least)
        t, off = (float(t) if number(t, 1e-09) else None, int(off) if number(off, 0) else None)
        at = self.at if off is None or self.off is None else min(max(0, self.at + off - self.off), len(self.keys))
        old = self.keys[at:]
        fresh = typed[:-1] == old
        if not fresh and t is not None and (t != self.t):
            fresh = old.startswith(typed) or 1 + sum(self._fit(old, typed[:-1])) >= sum(self._fit(old, typed))
        fresh = fresh and new and (typed != '')
        body = typed[:-1] if fresh else typed
        if not old.startswith(body) and self.keys.endswith(body):
            at = len(self.keys) - len(body)
            old = body
        p, n = self._fit(old, body)
        gaps = self.gaps[at:at + p] + [None] * (len(body) - p - n) + self.gaps[len(self.gaps) - n:len(self.gaps) if n else 0]
        if n and p + n < max(len(old), len(body)):
            gaps[-n] = None
        if not new:
            return gaps
        if fresh:
            after = n or p == len(old) == len(body)
            gap = t - self.t if after and t is not None and (self.t is not None) and (t >= self.t) else None
            self.fast = self.fast + 1 if gap is not None and gap < self.TOGETHER else 0
            gaps.append(gap)
        short = len(typed) < len(old) and old.startswith(typed)
        self.keys, self.gaps, self.at, self.off = (self.keys[:at] + typed, self.gaps[:at] + gaps, at, off)
        if fresh or short:
            self.t = None if short else t
        if self.fast >= self.MOST:
            self.gaps[-self.fast:] = [None] * self.fast
        return self.gaps[at:]

def _params(fn):
    return frozenset((p.name for p in inspect.signature(fn).parameters.values() if p.kind in (p.POSITIONAL_OR_KEYWORD, p.KEYWORD_ONLY)))

class Decoder:
    line = None
    off = 0
    seen = None
    presses = gaps = None

    def __init__(self, name):
        self.name = name
        self.mod = importlib.import_module(name if '.' in name else f'homerow.decoders.{name}')
        if PRELOAD and hasattr(self.mod, 'preload'):
            self.mod.preload()
        elif hasattr(self.mod, 'load'):
            self.mod.load()
        self.context_chars = getattr(self.mod, 'CONTEXT_CHARS', CONTEXT_CHARS)
        self.dec_params = _params(self.mod.decode)
        self.alt = getattr(self.mod, 'alternatives', None)
        self.alt_params = _params(self.alt) if self.alt is not None else frozenset()
        self.takes_fixed = 'fixed' in self.dec_params
        self.takes_live = 'live' in self.dec_params
        if 'gaps' in self.dec_params:
            self.presses = Presses()
        self._recent = None
        self.shade = None
        self.last = None

    def whole_word(self, req):
        typed, ctx, at = (req.get('typed'), req.get('context'), self.line)
        if not (isinstance(typed, str) and isinstance(ctx, str) and ctx and typed and (ctx[-1] not in ' \n') and (typed[0] not in ' \n') and (at is not None) and (at[0] == req.get('run'))):
            return (req, 0, '')
        n = next((i for i, c in enumerate(typed) if c in ' \n'), 0)
        old, end = (at[1] + at[2], ctx[-FROZEN_PROBE:])
        i = old.find(end, max(0, len(at[1]) - len(end)))
        j = i + len(end)
        rest = old[j:j + n]
        if not n or i < 0 or len(rest) < n or (' ' in rest) or ('\n' in rest) or (old[j + n:j + n + 1] not in (' ', '\n')):
            return (req, 0, '')
        q = dict(req, typed=typed[n:], context=ctx + rest)
        try:
            if isinstance(req.get('fixed'), dict):
                q['fixed'] = {str(int(k) - n): v for k, v in req['fixed'].items() if int(k) >= n}
            if isinstance(req.get('caps'), list):
                q['caps'] = [k - n for k in req['caps'] if k >= n]
            for name in ('against', 'hands'):
                if isinstance(req.get(name), list):
                    q[name] = [[max(0, x[0] - n), x[1] - n] + list(x[2:]) for x in req[name] if x[1] > n and (name == 'hands' or x[0] >= n)]
            if isinstance(req.get('pinned'), list):
                q['pinned'] = [[x[0] - n, x[1] - n] for x in req['pinned'] if x[0] >= n]
            if 'shown' in req:
                if not req['shown'].startswith(rest):
                    return (req, 0, '')
                q['shown'] = req['shown'][n:]
            if 'start' in req:
                if int(req['start']) < n:
                    return (req, 0, '')
                q['start'], q['end'] = (int(req['start']) - n, int(req['end']) - n)
        except (TypeError, ValueError, IndexError, AttributeError):
            return (req, 0, '')
        return (q, n, rest)

    def recent(self, recent):
        if recent is None:
            return None
        if not isinstance(recent, list) or not all((isinstance(w, str) for w in recent)):
            raise TypeError
        recent = recent[-RECENT_MAX:]
        if recent != self._recent:
            self._recent = recent
        return self._recent

    def sites(self, req):
        s = req.pop('sites', None)
        if s is not None and hasattr(self.mod, 'sites'):
            self.mod.sites(s)

    def request(self, req):
        self.sites(req)
        r = Request(req, self.recent(req.get('recent')))
        if 'caps' not in self.dec_params:
            r.caps = None
        if self.gaps is not None and any((g is not None for g in self.gaps)):
            r.gaps = self.gaps[:len(r.typed)]
        return r

    def learn(self, text, corrected, ended=True):
        fn = getattr(self.mod, 'learn', None)
        if fn is None:
            return []
        s = self.shade
        if s is not None and s[1].startswith(text) and (s[2][:len(text)] != text):
            low, was = (s[2][:len(text)].split(), text.split())
            corrected = [(c[0], c[1].translate(LOW)) if isinstance(c, tuple) and low[c[0]] != was[c[0]] else c for c in corrected]
            text = s[2][:len(text)]
        if 'ended' in _params(fn):
            return list(fn(text, corrected, ended=ended) or [])
        return list(fn(text, corrected) or []) if ended else []

    def _frame(self, r, params, slips):
        kw = {}
        if r.live and 'live' in params:
            kw['live'] = True
        if slips and 'slips' in params:
            kw['slips'] = True
        if slips and r.split and ('split' in params):
            kw['split'] = True
        if r.run is not None and 'run' in params:
            kw['run'] = r.run
        if r.recent is not None and 'recent' in params:
            kw['recent'] = r.recent
        if r.context_kind is not None and 'context_kind' in params:
            kw['context_kind'] = r.context_kind
        if r.context_app is not None and 'context_app' in params:
            kw['context_app'] = r.context_app
        if r.key_t is not None and 'key_t' in params:
            kw['key_t'] = r.key_t
        if r.gaps is not None and 'gaps' in params:
            kw['gaps'] = list(r.gaps)
        if r.caps is not None and 'caps' in params:
            kw['caps'] = list(r.caps)
        if r.against is not None and 'against' in params:
            kw['against'] = list(r.against)
        if r.marks and 'hands' in params:
            kw['hands'] = dict(r.marks)
        fixed = r.fixed
        if r.exact_shift == MARK_SLIPS and 'mark_slips' in params:
            kw['mark_slips'] = True
        for k in ('pause_line', 'pause_shown'):
            if getattr(r, k, False) and k in params:
                kw[k] = True
        if r.exact_shift:
            if 'exact_shift' in params:
                kw['exact_shift'] = True
            else:
                fixed = with_unshifted(r.typed, r.fixed)
        if not r.context:
            return (r.typed, fixed, '', kw)
        if self.context_chars is None and 'context' in params:
            kw['context'] = r.context
            return (r.typed, fixed, '', kw)
        window = context_window(r.context, CONTEXT_CHARS if self.context_chars is None else self.context_chars)
        if not window:
            return (r.typed, r.fixed, '', kw)
        framed = {i: c for i, c in enumerate(window)}
        framed.update(((i + len(window), v) for i, v in fixed.items()))
        if 'gaps' in kw:
            kw['gaps'] = [None] * len(window) + kw['gaps']
        if 'caps' in kw:
            kw['caps'] = [i + len(window) for i in kw['caps']]
        if 'against' in kw:
            kw['against'] = [(s + len(window), e + len(window), t) for s, e, t in kw['against']]
        return (encode(window) + r.typed, framed, window, kw)

    @staticmethod
    def _call(fn, params, text, fixed, kw, *args):
        if 'fixed' not in params:
            return fn(text, *args, **kw)
        try:
            return fn(text, *args, fixed=fixed or None, **kw)
        except Exception:
            single = single_only(fixed)
            if len(single) == len(fixed):
                raise
            return fn(text, *args, fixed=single or None, **kw)

    def _raw(self, r, slips):
        text, fixed, window, kw = self._frame(r, self.dec_params, slips)
        out = self._call(self.mod.decode, self.dec_params, text, fixed, kw)
        if not isinstance(out, str):
            raise TypeError
        if window:
            if out.startswith(window) or len(out) == len(text):
                return out[len(window):]
            return None
        return out

    def decode(self, r):
        if r.marks:
            return self._decode_marked(r)
        if not r.typed:
            if hasattr(self.mod, 'ready'):
                fn = self.mod.ready
                if r.context and 'context' in _params(fn):
                    fn(r.recent, r.run, r.context_kind, r.context_app, context=r.context)
                else:
                    fn(r.recent, r.run, r.context_kind, r.context_app)
            return ''
        u, U, W = uncapped(r, self.shade)
        self.last = (r, U, W)
        if u is r:
            if self.shade is not None and self.shade[0] != r.run:
                self.shade = None
            return self._decode(r, r.slips)
        text = check(r.typed, recase(r.typed, self._decode(u, u.slips), U, W, UP), r.fixed, r.slips, r.continues, lambda: recase(r.typed, self._raw(u, False), U, W, UP), r.exact_shift, r.split, lambda a, b: caps_free(r, a, b))
        self.shade = (r.run, r.context + text, u.context + recase(r.typed, text, U, W, LOW))
        return text

    def _decode(self, r, slips):
        if slips:
            return check(r.typed, self._raw(r, True), r.fixed, True, r.continues, lambda: self._raw(r, False), exact=r.exact_shift, split=r.split)
        return check(r.typed, self._raw(r, False), r.fixed, False, r.continues, exact=r.exact_shift)

    def _decode_marked(self, r):
        M, T = (r.M, r.T)
        u, U, W = HR.uncapped(r, self.shade, M, T)
        self.last = (r, U, W)
        if u is r:
            if self.shade is not None and self.shade[0] != r.run:
                self.shade = None
            return M.back(self._decode_m(r, r.slips))
        text = HR.check(T, HR.recase(T, self._decode_m(u, u.slips), U, W, UP, M), r.fixed, r.slips, r.continues, M, lambda: HR.recase(T, self._raw(u, False), U, W, UP, M), r.exact_shift, r.split, lambda a, b: HR.caps_free(r, a, b, M, T))
        text = M.back(text)
        self.shade = (r.run, r.context + text, u.context + M.back(HR.recase(T, text, U, W, LOW, M)))
        return text

    def _decode_m(self, r, slips):
        M, T = (r.M, r.T)
        if slips:
            return HR.check(T, self._raw(r, True), r.fixed, True, r.continues, M, lambda: self._raw(r, False), exact=r.exact_shift, split=r.split)
        return HR.check(T, self._raw(r, False), r.fixed, False, r.continues, M, exact=r.exact_shift)

    def capped(self, w):
        r, U, W = self.last or (None, (), ())
        if not w or not U:
            return w
        if r.marks:
            a, b, x = w
            M, T = (r.M, r.T)
            x = HR.recase(T[a:b], x, U, W, UP, M, a)
            ok = HR.caps_free(r, a, b, M, T) or HR.word_ok(T[a:b], x, _local(r.fixed, a, b), r.slips, r.continues and a == 0, r.exact_shift, r.split, M)
            return [a, b, M.back(x)] if ok else []
        a, b, x = w
        x = recase(r.typed[a:b], x, U, W, UP, a)
        ok = caps_free(r, a, b) or word_ok(r.typed[a:b], x, _local(r.fixed, a, b), r.slips, r.continues and a == 0, r.exact_shift, r.split)
        return [a, b, x] if ok else []

    def next_lines(self, r, shown):
        fn = getattr(self.mod, 'next_lines', None)
        if fn is None:
            return None
        params = _params(fn)
        if r.marks:
            M, T = (r.M, r.T)
            u, U, W = HR.uncapped(r, self.shade, M, T)
            typed, fixed, _, kw = self._frame(u, params, r.slips)
            out = self._call(fn, params, typed, fixed, kw, HR.recase(T, shown, U, W, LOW, M))
            return [(g, [(a, b, M.back(HR.recase(T[a:b], x, U, W, UP, M, a))) for a, b, x in ws]) for g, ws in out] if U and out else out
        u, U, W = uncapped(r, self.shade)
        typed, fixed, _, kw = self._frame(u, params, r.slips)
        out = self._call(fn, params, typed, fixed, kw, recase(r.typed, shown, U, W, LOW))
        return [(g, [(a, b, recase(r.typed[a:b], x, U, W, UP, a)) for a, b, x in ws]) for g, ws in out] if U and out else out

    def alternatives(self, r, start, end, n):
        start, end = (max(0, start), min(len(r.typed), end))
        if end <= start or n <= 0:
            return []
        if r.marks:
            return [r.M.back(x) for x in self._alternatives_marked(r, start, end, n)]
        word = next((j for j, (a, w, sp) in enumerate(tokens(r.typed)) if not sp and a == start and (a + len(w) == end)), None)
        tw = r.typed[start:end]
        fw = _local(r.fixed, start, end)
        slips = r.slips and word is not None
        out = []
        if word is not None:
            toks = tokens(self.decode(r))
            if r.split:
                toks = paired(tokens(r.typed), toks)
            if word < len(toks):
                out.append(toks[word][1])
        found = []
        u, U, W = uncapped(r, self.shade)
        if self.alt is not None:
            text, fixed, window, kw = self._frame(u, self.alt_params, slips)
            off = len(window)
            try:
                found = self._call(self.alt, self.alt_params, text, fixed, kw, start + off, end + off, n + 1)
            except Exception:
                if not out:
                    raise
        elif word is None:
            found = [self.decode(r)[start:end]]
        continues = r.continues and start == 0
        fu, free = (_local(u.fixed, start, end), word is not None and caps_free(r, start, end))
        for x in found:
            if not isinstance(x, str):
                continue
            if U:
                if not word_ok(tw, x, fu, slips, continues, r.exact_shift, r.split):
                    if len(x) != len(tw):
                        continue
                    x = held(tw, x, fu, r.exact_shift)
                x = recase(tw, x, U, W, UP, start)
            if not free and (not word_ok(tw, x, fw, slips, continues, r.exact_shift, r.split)):
                if len(x) != len(tw):
                    continue
                x = held(tw, x, fw, r.exact_shift)
            if x not in out:
                out.append(x)
                if len(out) >= n:
                    break
        if not out:
            out.append(held(tw, tw, fw, r.exact_shift))
        return out[:n]

def _alternatives_marked(self, r, start, end, n):
    M, T = (r.M, r.T)
    word = next((j for j, (a, w, sp) in enumerate(tokens(r.typed)) if not sp and a == start and (a + len(w) == end)), None)
    tw = T[start:end]
    fw = _local(r.fixed, start, end)
    slips = r.slips and word is not None
    out = []
    if word is not None:
        toks = tokens(self.decode(r))
        if r.split:
            toks = HR.paired(tokens(T), toks, M)
        if word < len(toks):
            out.append(toks[word][1])
    found = []
    u, U, W = HR.uncapped(r, self.shade, M, T)
    if self.alt is not None:
        text, fixed, window, kw = self._frame(u, self.alt_params, slips)
        off = len(window)
        try:
            found = self._call(self.alt, self.alt_params, text, fixed, kw, start + off, end + off, n + 1)
        except Exception:
            if not out:
                raise
    elif word is None:
        found = [self.decode(r)[start:end]]
    continues = r.continues and start == 0
    fu, free = (_local(u.fixed, start, end), word is not None and HR.caps_free(r, start, end, M, T))
    for x in found:
        if not isinstance(x, str):
            continue
        if U:
            if not HR.word_ok(tw, x, fu, slips, continues, r.exact_shift, r.split, M):
                if len(x) != len(tw):
                    continue
                x = HR.held(tw, x, fu, r.exact_shift, M)
            x = HR.recase(tw, x, U, W, UP, M, start)
        if not free and (not HR.word_ok(tw, x, fw, slips, continues, r.exact_shift, r.split, M)):
            if len(x) != len(tw):
                continue
            x = HR.held(tw, x, fw, r.exact_shift, M)
        x = M.back(x)
        if x not in out:
            out.append(x)
            if len(out) >= n:
                break
    if not out:
        out.append(M.back(HR.held(tw, tw, fw, r.exact_shift, M)))
    return out[:n]
Decoder._alternatives_marked = _alternatives_marked

def reads_caps(dec):
    fn = getattr(dec.mod, 'reads_caps', None)
    try:
        return 'caps' in dec.dec_params and callable(fn) and (fn() is True)
    except Exception:
        return False

def answer(dec, req):
    return respond(dec, req)[0]

def takes_hands(dec):
    f = getattr(getattr(dec, 'mod', None), 'takes_hands', None)
    if f is None or 'hands' not in _params(dec.mod.decode) or getattr(_keymap, 'HAND', ''):
        return False
    try:
        return bool(f())
    except Exception:
        return False

def takes_names(dec):
    f = getattr(getattr(dec, 'mod', None), 'takes_names', None)
    try:
        return f is not None and bool(f())
    except Exception:
        return False

def _runs_in(req, n):
    h = req.get('hands')
    if not h:
        return {}
    return {'hands': [[s, min(e, n), x] for s, e, x in h if s < n]}

def launcher_end(r):
    return (ENTER_AS_SHOWN or r.context_kind == 'launcher') and r.typed.endswith('\n')

def respond(dec, req, finals=None, t0=None):
    op, whole = (req.get('op'), getattr(dec, 'whole_word', None))
    dec.seen = None
    if whole is None or op not in ('decode', 'alternatives', 'run_next') or (not isinstance(req.get('typed'), str)):
        return _respond(dec, req)
    dec.sites(req)
    line = getattr(dec, 'presses', None)
    gaps = None if line is None else line.beside(req, op == 'decode')
    q, n, rest = whole(req)
    dec.gaps = gaps if gaps is None else gaps[n:]
    out, done = _respond(dec, q)
    if n:
        dec.seen, out = ((q, out), dict(out))
        if 'text' in out:
            out['text'] = rest + out['text']
        if out.get('changes'):
            out['changes'] = [dict(c, start=c['start'] + n, end=c['end'] + n, words=[[a + n, b + n, x] for a, b, x in c['words']]) for c in out['changes']]
    if op == 'decode':
        dec.off = n
        dec.line = (req.get('run'), req.get('context') or '', out['text']) if isinstance(out.get('text'), str) else None
    return (out, done)

def _respond(dec, req):
    op = req.get('op')
    rid = req.get('id')
    t = time.perf_counter()
    if 'hands' in req and isinstance(req.get('typed'), str):
        try:
            HR.runs(req.get('hands'), req['typed'])
        except HR.BadHands as e:
            return ({'id': rid, 'error': 'hands: %s' % e}, None)
        if req.get('hands') and (not takes_hands(dec)):
            return ({'id': rid, 'error': 'hands: this decoder does not take them'}, None)
    if op == 'decode':
        r = dec.request(req)
        if launcher_end(r):
            text = dec.decode(dec.request(dict(req, typed=r.typed[:-1], **_runs_in(req, len(r.typed) - 1))))
            if isinstance(text, str):
                text += '\n'
        else:
            text = dec.decode(r)
        mod = getattr(dec, 'mod', None)
        end = getattr(mod, 'line_end', None) if r.typed.endswith('\n') else None
        if end is not None:
            try:
                end(r.typed, text)
            except Exception:
                pass
        out = {'id': rid, 'text': text, 'ms': round((time.perf_counter() - t) * 1000, 2)}
        report = getattr(mod, 'slip_report', None)
        if report is not None:
            try:
                counts = report()
            except Exception:
                counts = None
            if counts:
                out['slip_read'] = {k: int(v) for k, v in counts.items()}
        return (out, (rid, r, text))
    if op == 'alternatives':
        r = dec.request(req)
        n = int(req.get('n', 6))
        alts = dec.alternatives(r, int(req['start']), int(req['end']), n)
        return ({'id': rid, 'alternatives': alts, 'ms': round((time.perf_counter() - t) * 1000, 2)}, None)
    if op == 'run_next' and RUN_NEXT:
        out = run_next_reply(dec, req)
        out['ms'] = round((time.perf_counter() - t) * 1000, 2)
        return (out, None)
    if op == 'ping':
        return ({'id': rid, 'ok': True}, None)
    if op == 'above':
        f = getattr(getattr(dec, 'mod', None), 'above', None)
        if f is None:
            return ({'id': rid, 'error': 'UnknownOp'}, None)
        text, app = (req.get('text', ''), req.get('app'))
        before, after = (req.get('before', ''), req.get('after', ''))
        if not all((isinstance(v, str) for v in (text, before, after))):
            return ({'id': rid, 'error': 'BadAbove'}, None)
        kind = req.get('context_kind')
        chat = req.get('chat')
        more = dict(chat=chat, members=req.get('members')) if isinstance(chat, str) and chat.strip() else {}
        files = req.get('files')
        if isinstance(files, list) and files:
            more['files'] = [x[:FILE_NAME_CHARS] for x in files[-FILES_MAX:] if isinstance(x, str)]
        return ({'id': rid, 'ok': bool(f(text, app if isinstance(app, str) else None, before, after, req.get('keep_box') is True, kind if isinstance(kind, str) else None, **more))}, None)
    if op == 'names':
        if not takes_names(dec):
            return ({'id': rid, 'error': 'UnknownOp'}, None)
        xs, part = (req.get('names'), req.get('part', 0))
        good = isinstance(xs, list) and all((isinstance(x, str) for x in xs)) and (type(part) is int) and (part >= 0)
        if not dec.mod.names(xs if good else [], part if good else -1, req.get('more') is True):
            return ({'id': rid, 'error': 'BadNames'}, None)
        return ({'id': rid, 'ok': True}, None)
    if op == 'learn':
        args = learn_args(req)
        if args is None:
            return ({'id': rid, 'error': 'BadLearn'}, None)
        return ({'id': rid, 'learned': len(dec.learn(*args))}, None)
    return ({'id': rid, 'error': 'UnknownOp'}, None)

def learn_args(req):
    text, corrected = (req.get('text'), req.get('corrected', []))
    if not isinstance(text, str) or '\n' in text or (not isinstance(corrected, list)):
        return None
    n = len(text.split())
    out = []
    for c in corrected:
        if isinstance(c, list) and len(c) == 2 and isinstance(c[1], str):
            i, shown = c
        else:
            i, shown = (c, None)
        if not isinstance(i, int) or isinstance(i, bool) or (not 0 <= i < n):
            return None
        out.append(i if shown is None else (i, shown))
    return (text, out, req.get('ended', True) is not False)

def _free(r, a, b):
    return caps_free(r, a, b) if not r.marks else HR.caps_free(r, a, b, r.M, r.T)

def _ok(r, a, b, x):
    if not r.marks:
        return word_ok(r.typed[a:b], x, _local(r.fixed, a, b), r.slips, False, r.exact_shift)
    return HR.word_ok(r.T[a:b], x, _local(r.fixed, a, b), r.slips, False, r.exact_shift, False, r.M)

def run_next_reply(dec, req, finals=None):
    rid = req.get('id')
    r = dec.request(req)
    shown_text = req.get('shown')
    if not isinstance(shown_text, str):
        raise TypeError
    tt, st = (tokens(r.typed), tokens(shown_text))
    if r.split:
        st = paired(tt, st) if not r.marks else HR.paired(tokens(r.T), st, r.M)
    if not same_spaces(tt, st):
        raise ValueError
    pinned = set()
    for x in req.get('pinned') or []:
        if isinstance(x, list) and len(x) == 2 and all((isinstance(i, int) and (not isinstance(i, bool)) for i in x)):
            pinned.add(tuple(x))
    n = req.get('n', RUN_NEXT_MAX)
    n = max(1, min(RUN_NEXT_MAX, n)) if isinstance(n, int) and (not isinstance(n, bool)) else RUN_NEXT_MAX
    changes = []
    for gap, ws in dec.next_lines(r, shown_text) or ():
        if len(changes) < n and all(((a, b) not in pinned and (not (r.continues and a == 0)) and (' ' not in x) and (_free(r, a, b) or _ok(r, a, b, x)) for a, b, x in ws)):
            changes.append({'start': ws[0][0], 'end': ws[0][1], 'text': ws[0][2], 'gap': round(gap, 3), 'words': [list(x) for x in ws]})
    return {'id': rid, 'changes': changes}

def between(fd, last):
    end = last + POLL_MS / 1000
    while time.monotonic() < end:
        if select.select([fd], [], [], 0)[0]:
            return

def serve(dec, proto, fd=0, finals=None):
    buf = b''
    eof = False
    idle = getattr(dec.mod, 'idle', None)
    paused = getattr(dec.mod, 'pause', None) if idle is not None and PAUSE_WORD else None
    pline = getattr(dec.mod, 'pause_line', None) if paused is not None else None
    lasked, llen = (None, 0)
    asked = None
    was = (None, None)
    tell = getattr(dec.mod, 'set_waiting', None) if idle is not None else None
    if tell is not None:
        try:
            tell(lambda: bool(select.select([fd], [], [], 0)[0]))
        except Exception:
            pass
    hold = POLL_MS > 0
    last = None
    wake = getattr(dec.mod, 'wake_fd', None) if idle is not None else None
    while not eof:
        if idle is not None:
            while not select.select([fd], [], [], 0)[0]:
                try:
                    more = idle()
                except Exception:
                    more = False
                if asked is not None:
                    try:
                        w = dec.capped(paused())
                    except Exception:
                        w = []
                    if w is not None:
                        if w and select.select([fd], [], [], 0)[0]:
                            break
                        if w:
                            n = getattr(dec, 'off', 0)
                            proto.write(json.dumps({'id': asked, 'final': True, 'pause': True, 'words': [[w[0] + n, w[1] + n, w[2]]]}) + '\n')
                            proto.flush()
                        asked, lasked = (None, asked if pline is not None else None)
                if lasked is not None:
                    try:
                        w = pline()
                    except Exception:
                        w = []
                    if w is not None:
                        n = getattr(dec, 'off', 0)
                        w = [[a + n, b + n, x] for a, b, x in w]
                        if len(w) > 1 or (w and w[0][1] < llen):
                            if select.select([fd], [], [], 0)[0]:
                                break
                            proto.write(json.dumps({'id': lasked, 'final': True, 'pause': True, 'line': True, 'words': w}) + '\n')
                            proto.flush()
                        lasked = None
                if not more:
                    break
            was, asked, lasked = ((asked, lasked), None, None)
        if hold and last is not None:
            between(fd, last)
        try:
            w = wake() if wake is not None else None
        except Exception:
            w = None
        woke = False
        while True:
            ready = select.select([fd] + ([w] if w is not None else []), [], [], SLEEP_LOOK_S)[0]
            if fd in ready:
                break
            if w is not None and w in ready:
                try:
                    dec.mod.woken()
                except Exception:
                    pass
                woke = True
                break
            if SLEPT.look():
                try:
                    getattr(dec.mod, 'after_sleep', lambda: None)()
                except Exception:
                    pass
        if woke:
            continue
        chunk = os.read(fd, 1 << 16)
        if not chunk:
            break
        before, t0 = (last, time.monotonic())
        last = t0
        buf += chunk
        while select.select([fd], [], [], 0)[0]:
            chunk = os.read(fd, 1 << 16)
            if not chunk:
                eof = True
                break
            buf += chunk
        *lines, buf = buf.split(b'\n')
        reqs = []
        for line in lines:
            if not line.strip():
                continue
            try:
                req = json.loads(line)
            except ValueError:
                req = None
            reqs.append(req if isinstance(req, dict) else {'op': 'bad'})
        last_decode = max((i for i, r in enumerate(reqs) if r.get('op') == 'decode'), default=-1)
        answered = []
        for i, req in enumerate(reqs):
            if req.get('op') == 'decode' and i < last_decode and (not str(req.get('typed', '')).endswith('\n')):
                dec.sites(req)
                if getattr(dec, 'presses', None) is not None:
                    dec.presses.beside(req)
                reply = {'id': req.get('id'), 'skipped': True}
            elif req.get('op') == 'bad':
                reply = {'id': None, 'error': 'BadRequest'}
            else:
                try:
                    reply, _ = respond(dec, req, None, t0)
                except Exception as e:
                    reply = {'id': req.get('id'), 'error': type(e).__name__}
            proto.write(json.dumps(reply) + '\n')
            if req.get('op') == 'names':
                req = {'op': 'names'}
            answered.append(getattr(dec, 'seen', None) or (req, reply) if 'text' in reply or 'changes' in reply else (req, reply))
        proto.flush()
        keys = [(q, a) for q, a in answered if q.get('op') not in ('case', 'names')]
        if not keys:
            (asked, lasked), last = (was, before)
        elif paused is not None:
            r, reply = keys[-1] if keys else ({}, {})
            if r.get('op') == 'decode' and r.get('live') and (str(r.get('typed', ''))[-1:] not in ('', ' ', '\n')) and ('text' in reply):
                asked, llen = (r.get('id'), len(str(r.get('typed', ''))))

def main(argv=None):
    p = argparse.ArgumentParser(prog='homerow.server', description=__doc__.split('\n')[0])
    p.add_argument('--decoder', default=DECODER, help='NAME: homerow/decoders/NAME.py, or a dotted module path')
    p.add_argument('--keep-stderr', action='store_true', help='leave stderr open after loading (tests)')
    args = p.parse_args(argv)
    name = args.decoder
    proto = os.fdopen(os.dup(1), 'w', encoding='ascii')
    os.dup2(2, 1)
    t = time.perf_counter()
    try:
        dec = Decoder(name)
    except Exception as e:
        proto.write(json.dumps({'ready': False, 'decoder': name, 'error': type(e).__name__, 'load_ms': round((time.perf_counter() - t) * 1000)}) + '\n')
        proto.flush()
        sys.exit(NOT_READY)
    gc.collect()
    gc.freeze()
    load_ms = round((time.perf_counter() - t) * 1000)
    hello = {'ready': True, 'decoder': dec.name, 'load_ms': load_ms, 'fixed': dec.takes_fixed, 'alternatives': dec.alt is not None, 'live': dec.takes_live, 'finals': False, 'learn_file': True}
    if PAUSE_WORD and hasattr(dec.mod, 'pause'):
        hello['pause_finals'] = True
    if reads_caps(dec):
        hello['caps'] = True
    if SETTINGS:
        hello['settings'] = SETTINGS
    if RUN_NEXT:
        hello['run_next'] = hasattr(dec.mod, 'next_lines')
    if hasattr(dec.mod, 'ready') and 'context' in _params(dec.mod.ready):
        hello['ready_context'] = True
    parts = getattr(getattr(dec.mod, '_engine', None), 'off', None)
    if parts is not None:
        hello['off'] = list(parts)
    keeps = getattr(dec.mod, 'learn_file', None)
    if keeps is not None and keeps():
        hello['learn_file'] = True
        hello['learn_file_lines'] = int(getattr(getattr(dec.mod, '_engine', None), 'lines_given', 0))
    hand = hand_line()
    if hand is not None:
        hello['hand'] = hand
    if takes_hands(dec):
        hello['hands'] = 1
    if takes_names(dec):
        hello['names'] = 1
    proto.write(json.dumps(hello) + '\n')
    proto.flush()
    if not args.keep_stderr:
        devnull = os.open(os.devnull, os.O_WRONLY)
        os.dup2(devnull, 2)
        os.dup2(devnull, 1)
    serve(dec, proto)
if __name__ == '__main__':
    main()
