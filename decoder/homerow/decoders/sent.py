# The sentence decoder: reads the whole text typed so far and shows the reading with the highest
# P(text) x P(keys | text), answering the server's requests (decode, alternatives, learn, next readings).
import functools
import json
import math
import os
import re
import sys
import time
from homerow import slips as SL
from homerow import split as SPL
from homerow.sentence import retype as RT
from homerow.sentence import standing
from homerow.sentence import off as part_off
from homerow.sentence import slipcount as SC
from homerow import keymap as _KM
from homerow.keymap import CANDIDATES, HOME_KEYS, SHIFTED, encode
CONTEXT_CHARS = None
KEEP_LINE = 4000
JOIN_MAX = 40
WINDOW_PROBE = 64
SESSION_PIECES = 1500
UNSHIFTED = {k: frozenset((c for c in v if not (c.isupper() or c in SHIFTED))) for k, v in CANDIDATES.items()}
SHIFTS = {k: frozenset((c for c in v if c.isupper() or c in SHIFTED)) for k, v in CANDIDATES.items()}
ONE_HAND = getattr(_KM, 'HAND', '') in ('left', 'right') and _KM.HAND_ROWS == 'all'
_engine = None
_run = None
_recent = []
_times = None
_app = None
_against = None
_hands = None
_pause_line = False
_typing = None
_sites = None
RETYPE = os.environ.get('HOMEROW_SENT_RETYPE', '1') not in ('', '0')
try:
    PAUSE_ADDRESS = int(os.environ.get('HOMEROW_SENT_PAUSE_ADDRESS', '').strip() or 0)
except ValueError:
    PAUSE_ADDRESS = 0
_rt = None
SLIP_EVERY = 200
SLIP_KINDS = ('exact', 'near', 'missed', 'repeated', 'swapped', 'stray', 'space', 'rare')
_slip = None
_slip_ready = []
_sc = None
_sc_t = None
_sc_done = None
_sc_in = False
_sc_idle = False
_gaps = None
_po = None
_po_due = False
_po_wait = []
_keeper = None
_words = None
_skip = None

def _open():
    global _engine, _times, _keeper, _skip, _words
    if _engine is None:
        from homerow import record as REC
        if not os.environ.get('HOMEROW_SENT_TEXT') and (not os.environ.get('HOMEROW_SENT_FRONT')):
            earlier, recent, kinds = REC.personal_files()
            if earlier:
                os.environ['HOMEROW_SENT_TEXT'] = earlier
            if recent:
                os.environ['HOMEROW_SENT_FRONT'] = recent
            if 'HOMEROW_SENT_PLACES' not in os.environ:
                os.environ['HOMEROW_SENT_PLACES'] = REC.places(kinds)
        if REC.on():
            os.environ.setdefault('HOMEROW_SLIPS_FILE', REC.SLIPS)
        else:
            os.environ['HOMEROW_SLIPS_FILE'] = ''
            os.environ['HOMEROW_SLIPS_ONLINE'] = '0'
        from homerow import sentence
        _engine = sentence.open_engine()
        _person()
        if os.environ.get('HOMEROW_SENT_TIMES', '') not in ('', '0'):
            from homerow.sentence.times import Times
            _times = Times()
    return _engine

def load():
    _open()

def preload():
    _open()

def reads_caps():
    return True

def plain(s):
    return all((' ' <= c <= '~' or c == '\n' for c in s))

def codes_of(typed, fixed, caps, E):
    out, caps = ([], set(caps or ()))
    for i, c in enumerate(typed):
        if c == ' ' or c == '\n':
            out.append(E.SPACE if c == ' ' else E.BREAK)
        elif c not in HOME_KEYS:
            out.append(E.char(c))
        else:
            a = (fixed or {}).get(i)
            if not a or i in caps:
                out.append(E.key(c, 0))
            elif len(a) == 1 and (not (len(SHIFTS[c]) == 1 and a in SHIFTS[c])):
                out.append(E.known(a))
            elif set(a) <= SHIFTS[c]:
                out.append(E.key(c, 1))
            elif set(a) <= UNSHIFTED[c] or (ONE_HAND and set(a) <= UNSHIFTED[c] | SHIFTS[c]):
                out.append(E.key(c, 0))
            else:
                return None
        if out[-1] is None:
            return None
    return out

def codes_marked(typed, fixed, caps, E, marks, U):
    out, caps, fixed = ([], set(caps or ()), fixed or {})
    for i, c in enumerate(typed):
        h = marks.get(i)
        if h is None:
            one = codes_of(c, {0: fixed[i]} if i in fixed else None, [0] if i in caps else None, E)
            if one is None:
                return None
            out.append(U.remap(one)[0])
            continue
        H = U.left if h == 'left' else U.right
        if c == ' ' or c == '\n':
            out.append(E.SPACE if c == ' ' else E.BREAK)
        elif c not in H.idx:
            out.append(H.CODE.get(c))
        else:
            a = fixed.get(i)
            key = H.base + 2 * H.idx[c]
            if not a or i in caps:
                out.append(key)
            elif len(a) == 1 and (not (len(H.shifts[c]) == 1 and a in H.shifts[c])):
                out.append(U.held(a, H))
            elif set(a) <= H.shifts[c]:
                out.append(key + 1)
            elif set(a) <= H.unshifted[c] | H.shifts[c]:
                out.append(key)
            else:
                return None
        if out[-1] is None:
            return None
    return out

def words(text):
    out, sep, a = ([], '', 0)
    for i, c in enumerate(text):
        if c == ' ' or c == '\n':
            out.append((sep, text[a:i]))
            sep, a = (c, i + 1)
    out.append((sep, text[a:]))
    return out

def words_for(typed, text):
    sw = words(text)
    c = SPL.counts([k for _, k in words(typed)], [w for _, w in sw])
    if c is None or 2 not in c:
        return sw
    out, i = ([], 0)
    for m in c:
        out.append((sw[i][0], ' '.join((w for _, w in sw[i:i + m]))))
        i += m
    return out

def _spot(typed, shown, n):
    i = j = 0
    for (sep, k), (_, x) in zip(words(typed), words_for(typed, shown)):
        i, j = (i + len(sep), j + len(sep))
        if j + len(x) >= n:
            break
        i, j = (i + len(k), j + len(x))
    r = n - j
    if r < 0:
        return None
    if r == 0 or r == len(x):
        return (i + (len(k) if r else 0), 0)
    return (i + r, r) if len(k) == len(x) else None

def _place(typed, shown, n):
    i = j = 0
    for (sep, k), (_, x) in zip(words(typed), words_for(typed, shown)):
        if n <= i + len(sep):
            return j + n - i
        i, j = (i + len(sep), j + len(sep))
        if n < i + len(k):
            return j + n - i if len(k) == len(x) else None
        i, j = (i + len(k), j + len(x))
    return j if n == i else None

def slip_kind(k, w):
    m = encode(w)
    if m == k:
        return 'exact'
    if ' ' in w:
        return 'space'
    n, x = (len(k), len(m))
    if n == x:
        d = [i for i in range(n) if k[i] != m[i]]
        if len(d) == 1:
            return 'near' if k[d[0]] in SL.NEIGHBOURS.get(m[d[0]], ()) else 'rare'
        if len(d) == 2 and d[1] == d[0] + 1 and (k[d[0]] == m[d[1]]) and (k[d[1]] == m[d[0]]):
            return 'swapped'
        return 'rare'
    if x == n + 1:
        return 'missed' if any((m[:i] + m[i + 1:] == k for i in range(x))) else 'rare'
    if n == x + 1:
        extra = [i for i in range(n) if k[:i] + k[i + 1:] == m]
        if any((k[j] == k[i] for i in extra for j in (i - 1, i + 1) if 0 <= j < n)):
            return 'repeated'
        if any((k[i] in SL.NEIGHBOURS.get(k[j], ()) for i in extra for j in (i - 1, i + 1) if 0 <= j < n)):
            return 'stray'
    return 'rare'

def _count(kind):
    global _slip
    if _slip is None:
        _slip = dict.fromkeys(('words',) + SLIP_KINDS, 0)
    _slip['words'] += 1
    _slip[kind] += 1
    if _slip['words'] >= SLIP_EVERY:
        if len(_slip_ready) < 4:
            _slip_ready.append(dict(_slip, **_reply_counts(), **_retype_counts()))
        _slip = None
_reply_at = 0
_late_at = 0
ABOVE = ('above_lines', 'above_late', 'above_set', 'above_box')
_above_at = (0,) * len(ABOVE)

def _reply_counts():
    global _reply_at, _above_at, _late_at
    out = {}
    R = getattr(_engine, 'reply', None)
    if R is not None:
        n = int(getattr(_engine, 'reply_lines', 0))
        out = {'reply_lines': n - _reply_at, 'reply_pieces': len(getattr(_engine, 'rids', []) or []), 'reply_failed': int(getattr(R, 'failures', 0))}
        _reply_at = n
        if getattr(_engine, 'reply_live', False):
            m = int(getattr(_engine, 'reply_late', 0))
            out['reply_late'] = m - _late_at
            _late_at = m
    a = tuple((int(getattr(_engine, k, 0)) for k in ABOVE))
    if any(a):
        out.update({k: n - m for k, n, m in zip(ABOVE, a, _above_at)}, above_pieces=len(getattr(_engine, 'aids', []) or []))
        _above_at = a
    return out

def above(text, app=None, before='', after='', keep_box=False, kind=None, chat=None, members=None, files=None):
    e = _open()
    if e is None or not hasattr(e, 'set_above'):
        return False

    def s(v):
        return v if isinstance(v, str) else ''
    more = {}
    if isinstance(chat, str) and chat.strip():
        more = dict(chat=chat, members=[m for m in members if isinstance(m, str)][:12] if isinstance(members, list) else [])
    if isinstance(files, list) and files:
        more['files'] = files
    e.set_above(s(text), app if isinstance(app, str) else None, s(before), s(after), keep_box is True, kind, **more)
    return True

def _note(r, typed, text, over=False):
    if getattr(r, 'marked', False):
        return
    try:
        tw, sw = (words(typed), words_for(typed, text))
        kinds, at, pos = ([], [], len(r.text))
        for i in range(min(len(sw) - (0 if over else 1), len(tw) - 1)):
            if tw[i][0] != sw[i][0]:
                break
            pos += len(sw[i][0])
            kinds.append(slip_kind(tw[i][1], sw[i][1]))
            at.append(pos)
            pos += len(sw[i][1])
        for i in range(len(kinds) - 1):
            if 'exact' not in (kinds[i], kinds[i + 1]) and sw[i + 1][0] == ' ' and (len(tw[i][1]) != len(sw[i][1])) and (tw[i][1] + tw[i + 1][1] == encode(sw[i][1] + sw[i + 1][1])):
                kinds[i] = kinds[i + 1] = 'space'
        mid = _mid(r)
        for i, kind in enumerate(kinds):
            if not (i == 0 and mid) and at[i] >= r.counted and any((c in HOME_KEYS for c in tw[i][1])):
                _count(kind)
        if kinds:
            r.counted = max(r.counted, at[-1] + len(sw[len(kinds) - 1][1]))
    except Exception:
        pass

def _mid(r):
    if not r.text:
        return False
    c = r.text[-1]
    if c in ' \n' or ' ' < c <= '~':
        return c not in ' \n'
    known = getattr(getattr(r, 'E', None) or _engine, 'known', None) or (lambda x: x if ' ' < x <= '~' else None)
    return standing(c, known) not in (' ', '\n')

def pause():
    if _typing is None or _run is None or _run[1].typed != _typing or (not hasattr(_engine.live, 'paused')):
        return []
    r, t = (_run[1], _typing)
    if getattr(_engine.live, 'address', False) and (PAUSE_ADDRESS < 1 or (PAUSE_ADDRESS < 2 and ' ' not in r.text + t)):
        return []
    a = max(t.rfind(' '), t.rfind('\n')) + 1
    if a >= len(t) or (a == 0 and _mid(r)):
        return []
    w = _engine.live.paused()
    if getattr(_engine, 'people', None) is not None:
        w = _engine.people.paused(_engine, w)
    return None if w is None else [a, len(t), w] if w else []

def pause_line():
    live = getattr(_engine, 'live', None)
    if not _pause_line or _typing is None or _run is None or (_run[1].typed != _typing) or (getattr(live, 'back', None) is None):
        return []
    r, t = (_run[1], _typing)
    if getattr(live, 'address', False) or getattr(r, 'marked', False) or (_mid(r) and ' ' not in t):
        return []
    ws = live.paused_line()
    if not ws:
        return ws
    keys, now, out, b = (words(t), words_for(t, r.shown), [], len(t))
    n = len(keys)
    if len(now) != n or len(ws) < n - (keys[0][1] == ''):
        return []
    for i in range(n - 1, -1, -1):
        a = b - len(keys[i][1])
        if keys[i][1]:
            w = ws[i - n]
            if w != now[i][1] and (not (i == 0 and _mid(r))):
                out.append([a, b, w])
        b = a - len(keys[i][0])
    head = [w for w in ws[:-1]]
    live.offered = live._at_space and (live._at_space[0], ''.join((s + w for (s, _), w in zip(live._line[1], head))))
    return out[::-1]

def slip_report():
    return _slip_ready.pop(0) if _slip_ready else None

def line_end(typed, text):
    if _run is None or not typed.endswith('\n'):
        return
    r = _run[1]
    k = typed[:-1]
    if r.typed != k or r.at != r.text:
        return
    t = text[:-1] if isinstance(text, str) and text.endswith('\n') else r.shown
    _note(r, k + '\n', t + '\n')
    _retype_end(r)

def _words_do(f):
    global _words
    try:
        return f()
    except Exception as e:
        _words = None
        part_off('keys', e)

def _counts():
    global _rt
    if _rt is None:
        _rt = RT.Counts()
    return _rt

def _retype_counts():
    return _counts().report() if RETYPE and _engine is not None else {}

def _retype_seen(r, typed, context):
    sc = _slips()
    if (not RETYPE or r.two) and sc is None and (_person() is None):
        return
    try:
        live, LV = (getattr(_engine, 'live', None), sys.modules.get('homerow.sentence.live'))
        ok = live is not None and LV is not None and (r.full is not None) and hasattr(live, 'states')
        old = r.rt.L
        r.rt.seen(typed, context, live if ok else None, r.full, LV, t=_sc_t if sc is not None else None)
        if _words is not None and (_hands or getattr(r, 'hm', None)):
            at = len(r.rt.L) - len(typed)
            r.hm = {**{p: h for p, h in (getattr(r, 'hm', None) or {}).items() if p < at}, **{at + i: h for i, h in (_hands or {}).items()}}
        if sc is not None:
            sc.step(old, r.rt.L, _sc_t)
    except Exception:
        pass

def _retype_end(r, wide_ok=True):
    if getattr(r, 'marked', False):
        if _words is not None and getattr(r, 'hm', None):
            U, sc = (_union(), _slips())
            _words_do(lambda: _words.take(r.rt, r.rt.ended(), sc.median if sc is not None else None, r.hm, {'left': U.left.key_of, 'right': U.right.key_of}))
        return
    on, sc, po = (RETYPE and (not r.two), _slips(), _person())
    if not on and sc is None and (po is None) and (_words is None):
        return
    try:
        out = r.rt.ended()
    except Exception as e:
        if po is not None:
            _po_stop(e)
        return
    if po is not None:
        _online_line(po, r, out)
    if _words is not None:
        _words_do(lambda: _words.take(r.rt, out, sc.median if sc is not None else None))
    if on:
        try:
            C = _counts()
            for a, d, kind, fw in out:
                C.word(a, d, kind, fw, wide_ok)
        except Exception:
            pass
    if sc is not None:
        try:
            _slips_line(sc, r, out)
        except Exception:
            pass

def _ctx_timing():
    from homerow.sentence import search as SD_
    T = SD_.TAB
    sc = _slips() if T is not None and getattr(T, 'ctxd', False) and T.timing else None
    return sc is not None and sc.median is not None
_COL = {} if getattr(_KM, 'HAND', '') else {c: i for i, c in enumerate('asetgynioh')}
_pairs_own = (None, -1, None)

def _own_pairs(G, sc):
    global _pairs_own
    if _pairs_own[0] is not G or not 0 <= sc.gaps - _pairs_own[1] < 64:
        _pairs_own = (G, sc.gaps, G.own_pairs(sc.pairs))
    return _pairs_own[2]

def _line_taus(r, keys=None, nonempty=False):
    sc, T = (_slips(), getattr(r, 'rt', None))
    if sc is None or sc.median is None or T is None or (T.L is None) or (T.T is None) or (len(T.T) != len(T.L)):
        return None
    L, tt, cut, m = (T.L, list(T.T), getattr(T, 'cut', ()), 0)
    if keys is not None:
        seps = (_engine.SPACE, _engine.BREAK)
        m = len(keys) - len(L)
        if m < 0 or any(((k in seps) != (c in ' \n') for k, c in zip(keys[m:], L))):
            return None
        L, tt = (''.join((' ' if k in seps else '.' for k in keys[:m])) + L, [None] * m + tt)
    from homerow.sentence import search as SD
    G = getattr(SD.TAB, 'gaps', None)
    own = _own_pairs(G, sc) if G is not None else None
    out, cur = ([], [])
    for p, ch in enumerate(L):
        g = sc._gap(tt[p - 1], tt[p]) if p and p - m not in cut else None
        if G is not None:
            x, y = (_COL.get(L[p - 1]) if p else None, _COL.get(ch))
            b = G.step(g, sc.median, own[x][y] if x is not None and y is not None else 0.0) if g is not None else None
        else:
            b = sc.bucket(g)
            b = None if b == 'x' else int(b)
        if ch not in (' ', '\n'):
            cur.append(b)
            continue
        out.append(tuple(cur) if nonempty else tuple(cur) + (b,))
        cur = []
    out.append(tuple(cur))
    if nonempty:
        return [x for x in out if x]
    return out[1:] if L[:1] in (' ', '\n') else out

def _close(typed):
    SD_ = sys.modules.get('homerow.sentence.search')
    if not _gaps or SD_ is None or getattr(SD_.TAB, 'order', None) is None:
        return {}
    from homerow.sentence.slipctxtab import close_ms
    ms = {i: close_ms(g) for i, g in enumerate(_gaps[:len(typed)]) if i and typed[i] in HOME_KEYS and (typed[i - 1] in HOME_KEYS)}
    return {i: x for i, x in ms.items() if x is not None}

def _close_slip(r, s, keys, meant):
    near = getattr(r, 'line_near', None)
    if not near:
        return False
    close = lambda i: 0 < i < len(keys) and len(r.rt.L) - s - i in near
    if len(keys) == len(meant):
        i = next((i for i, (a, b) in enumerate(zip(keys, meant)) if a != b), 0) + 1
        return close(i) and keys[i - 1:i + 1] == meant[i - 1:i + 1][::-1]
    beside = lambda i: close(i) and abs(_COL.get(keys[i - 1], 99) - _COL.get(keys[i], -99)) == 1
    return len(keys) == len(meant) + 1 and any((keys[:i] + keys[i + 1:] == meant and (beside(i) or beside(i + 1)) for i in range(len(keys))))

def _slips():
    global _sc
    if _sc is None:
        path = SC.enabled()
        if path is None:
            return None
        _sc = SC.Counts(path)
        if _sc.why is not None:
            return None
        import atexit
        atexit.register(lambda: _sc.save(force=True))
    return _sc if _sc.why is None else None

def _slips_line(sc, r, out):
    T = r.rt
    sc.end(_sc_t if _sc_in else _sc_done)
    if T.L is None:
        return
    sp = RT.spans(T.L)
    done = getattr(T, 'sc_words', 0)
    T.sc_words = len(sp)
    retyped = [(a.keys, a.final, a.finished, a.times, a.pre, a.full, a.after) for a, d, kind, fw in out if d == 1 and kind and (kind != 'space') and (a.final is not None)]
    if r.two or (done >= len(sp) and (not retyped)):
        return
    shown = T.text.split()
    words = []
    if len(shown) == len(sp):
        for j in range(done, len(sp)):
            s, e = sp[j]
            tt = [T.T[s - 1] if 0 < s <= len(T.T) else None] + [T.T[i] if i < len(T.T) else None for i in range(s, e)] + [T.T[e] if e < len(T.T) else None]
            words.append((T.L[s:e], encode(shown[j].lower()), tt, T.L[max(0, s - 3):s]))
    sc.line(retyped, words)
    sc.save()

def _retype_close(r):
    if not RETYPE:
        return
    try:
        C = _counts()
        if r is not None:
            _retype_end(r, wide_ok=False)
        for w in ([C.on[:4]] if C.on is not None else []) + C.wait:
            C.drop(*w)
        C.wait, C.on = ([], None)
    except Exception:
        pass

def _retype_idle():
    C = _rt
    if C is None or (C.on is None and (not C.wait)) or _engine is None:
        return False
    live = _engine.live
    try:
        if C.on is None:
            a, d, fw, placed = C.wait.pop(0)
            C.on = (a, d, fw, placed, live._reading(a.S0, a.words, a.at))
        a, d, fw, placed, g = C.on
        kept, taus = ((live.beam, live.inner, live.delta), getattr(live, 'taus', None))
        (live.beam, live.inner, live.delta), live.taus = (RT.WIDE, None)
        try:
            next(g)
        finally:
            (live.beam, live.inner, live.delta), live.taus = (kept, taus)
        return True
    except StopIteration as e:
        C.on = None
        C.wide_done(a, d, fw, placed, e.value)
        return True
    except Exception:
        if C.on is not None:
            C.drop(*C.on[:4])
        C.on = None
        return True

def _person():
    global _po
    if _po is None:
        if os.environ.get('HOMEROW_SLIPS_ONLINE', '') in ('', '0') or '--final-worker' in sys.argv:
            _po = False
        elif _engine is not None:
            _po = False
            try:
                from homerow.sentence import search as SD, slipperson as SP
                if SD.TAB is not None:
                    del _po_wait[:]
                    P = SP.Person(SD.TAB, **SP.settings())
                    frozen = os.environ.get('HOMEROW_SLIPS_ONLINE_FROZEN', '').strip()
                    sc = _slips()
                    if frozen:
                        with open(os.path.expanduser(frozen), encoding='utf-8') as f:
                            P.frozen = P.load(json.load(f))
                        if not P.frozen:
                            raise ValueError('HOMEROW_SLIPS_ONLINE_FROZEN: not a state of this table')
                    elif sc is not None:
                        if not P.load(sc.online) or 2 * P.words < sum(sc.words.values()):
                            P.rebuild(sc, [])
                        if P.which is not None and (not P.which.seeded):
                            P.which.seed(sc.slips)
                            P.refresh()
                        sc.online_dump = P.dump
                    SD.TAB.person = P
                    _po = P
            except Exception as e:
                _po = False
                part_off('person', e)
    return _po or None

def _po_stop(e):
    global _po, _po_due
    P, _po, _po_due = (_po, False, False)
    del _po_wait[:]
    try:
        from homerow.sentence import search as SD
        if P and SD.TAB is not None and (SD.TAB.person is P):
            SD.TAB.person = None
    except Exception:
        pass
    if _sc is not None:
        _sc.why = 'the slip multipliers stopped'
    part_off('person', e)

def _posteriors(r, js):
    out = {}
    live, LV = (getattr(_engine, 'live', None), sys.modules.get('homerow.sentence.live'))
    if live is None or LV is None or r.full is None or (not hasattr(live, 'states')):
        return out
    done = [w for w in LV.words_of_keys(r.full)[:-1] if w != ('', [])]
    shown = r.rt.text.split()
    key = getattr(live, '_k', None) or LV._key
    for j in js:
        S = live.states.get(key(done[:j + 1])) if j < len(done) else None
        if S is None or not S.pool or j >= len(shown):
            continue
        x, top = (shown[j].lower(), max((h.b for h in S.pool)))
        tot = mine = 0.0
        for h in S.pool:
            w = h.text.split()
            if len(w) > j:
                e = math.exp(h.b - top)
                tot += e
                mine += e if w[j].lower() == x else 0.0
        if tot > 0:
            out[j] = mine / tot
    return out

def _apostrophes_left_out(keys, word):
    return "'" in word and keys == encode(word.lower().replace("'", ''))

def _online_words(P, r, final=False):
    global _po_due
    from homerow.sentence import slipperson as SP
    T = r.rt
    L = T.L
    if L is None or P.frozen:
        return
    sp = RT.spans(L)
    fin = len(sp) if final else sum((1 for _, e in sp if e < len(L)))
    done = min(getattr(T, 'po_done', 0), fin)
    shown = T.text.split()
    if fin > done and (not r.two) and (len(shown) == len(sp)):
        post = _posteriors(r, range(done, fin))
        T.post = {**(getattr(T, 'post', None) or {}), **post}
        tz = _line_taus(r, nonempty=True) if P.rule == 'ctx' and P.tab.timing else None
        got = []
        for j in range(done, fin):
            s, e = sp[j]
            keys, meant = (L[s:e], encode(shown[j].lower()))
            if _apostrophes_left_out(keys, shown[j]):
                continue
            sl = SP.slip_of(keys, meant, P.rule) if keys != meant else None
            if sl is not None and _close_slip(r, s, keys, meant):
                continue
            got.append((SP.letters_sym(meant), sl, post.get(j, 0.0) * P.w['kept'] if sl else 0.0, SP.pre_letters(L, s) if P.rule == 'ctx' else None, tz[j] if tz is not None and j < len(tz) and (len(tz[j]) == e - s) else None))
        _po_wait.extend(got)
        _po_due = True
    T.po_done = fin

def _online_flush(P):
    while _po_wait:
        sym, sl, w, pre, tau = _po_wait.pop(0)
        P.word(sym, sl, w, provisional=True, pre=pre, tau=tau)

def _online_line(P, r, out):
    global _po_due
    from homerow.sentence import slipperson as SP
    if P.frozen:
        return
    try:
        _online_words(P, r, final=True)
        said = os.environ.get('HOMEROW_SLIPS_ONLINE_LABELS', '') == 'said'
        labels, T, kept = ([], r.rt, None)
        if not said:
            for a, d, kind, fw in out:
                if d != 1 or not kind or kind == 'space' or (a.final is None):
                    continue
                if P.stay is None or a.finished:
                    sl = SP.slip_of(a.keys, a.final, P.rule)
                    if sl is not None:
                        labels.append((sl, P.w['retyped' if a.finished else 'mid'], a.keys, a.final, None))
                else:
                    for f, sl, b, x in P.caught(a.keys, a.word, SP.pre_letters(a.pre, len(a.pre)) if P.rule == 'ctx' else ()):
                        labels.append((sl, P.w['mid'] * x, f, a.word, b))
            if T.L is not None and (not r.two):
                sp, shown = (RT.spans(T.L), T.text.split())
                if len(shown) == len(sp):
                    sure = getattr(T, 'post', None) or {}
                    for j in range(getattr(T, 'po_kept', 0), len(sp)):
                        k, m = (T.L[sp[j][0]:sp[j][1]], encode(shown[j].lower()))
                        sl = SP.slip_of(k, m, P.rule) if k != m and (not _apostrophes_left_out(k, shown[j])) else None
                        if sl is not None and _close_slip(r, sp[j][0], k, m):
                            sl = None
                        if sl is not None:
                            labels.append((sl, P.w['kept'] * sure.get(j, 1.0), k, m, None))
                kept = len(sp)
        _online_flush(P)
        P.settle()
        for sl, w, k, m, b in labels:
            P.slip(sl[0], sl[1], w)
            P.label(k, m, w if w > 0 else 1.0, b)
        if P.spaces is not None and (not said):
            _online_spaces(P.spaces, T, out)
        if kept is not None:
            T.po_kept = kept
        _po_due = True
    except Exception as e:
        _po_stop(e)

def _online_spaces(S, T, out):
    for a, d, kind, fw in out:
        if a.space is not None:
            S.slip(a.space[0])
    if T.L is None:
        return
    sp = RT.spans(T.L)
    shown = [encode(w.lower()) for w in T.text.split()]
    al, done, line = (RT.align([T.L[s:e] for s, e in sp], shown), getattr(T, 'po_spaces', 0), [])
    for a, b, c, d in al or ():
        if a >= done:
            line += [len(k) for k in shown[c:d]]
            if (b - a, d - c) != (1, 1):
                S.slip('missed' if b - a < d - c else 'extra' if b - a > d - c else 'moved')
        e = sp[b - 1][1]
        if line and (b == len(sp) or T.L[e:e + 1] == '\n'):
            S.line(line)
            line = []
    T.po_spaces = len(sp)

def online_said(pairs):
    global _po_due
    P = _person()
    if P is None or P.frozen:
        return None
    from homerow.sentence import slipperson as SP
    try:
        got = [(sl, t, m) for sl, t, m in ((SP.slip_of(t, m, P.rule) if t != m else None, t, m) for t, m in pairs) if sl is not None]
        for sl, t, m in got:
            P.slip(sl[0], sl[1], 1.0)
            P.label(t, m)
    except Exception as e:
        _po_stop(e)
        return None
    _po_due = True
    return len(got)

def _online_refresh():
    global _po_due
    if _po_due and _po:
        _po_due = False
        try:
            _online_flush(_po)
            _po.refresh()
            if _sc is not None:
                _sc.dirty = True
        except Exception as e:
            _po_stop(e)

class Run:

    def __init__(self, E):
        self.E = E
        self.text, self.keys, self.ends = ('', [], [0])
        self.at = None
        self.typed, self.codes, self.shown = ('', [], '')
        self.ag = ()
        self.lead = 0
        self.counted = 0
        self.near, self.kept = ({}, {})
        self.line_near = {}
        self.full = None
        self.kind, self.again = (None, False)
        self.ready_for = None
        self.rt = RT.Track()
        self.two = False

    def freeze(self, context):
        if self.text and (not context.startswith(self.text)):
            k = _window(self.text, context)
            if k:
                context = self.text[:k] + context
        if context == self.text:
            return
        if context.startswith(self.text) and self.at == self.text:
            part = context[len(self.text):]
            _note(self, self.typed, part, self.shown.startswith(part) and self.shown[len(part):len(part) + 1] in (' ', '\n'))
        if context.startswith(self.text) and self.at == self.text and self.shown.startswith(context[len(self.text):]):
            n = len(context) - len(self.text)
            at = _spot(self.typed, self.shown, n)
            if at is not None:
                cut, part = at
                self.kept.update({len(self.keys) + i: ms for i, ms in self.near.items() if i < cut - part})
                self.keys += self.codes[:cut - part] + [self._key(c) for c in standing(self.shown[n - part:n], self.E.known)]
                self.text = context
                return
        n = 0
        while n < min(len(context), len(self.text)) and context[n] == self.text[n]:
            n += 1
        while n and (not n == len(context) == len(self.text)) and (n == len(self.text) or self.text[n - 1] not in ' \n'):
            n -= 1
        self.counted = min(self.counted, n)
        if _leads(self.E) and (self.at is None or not context.startswith(self.text)):
            self.keys = [self._key(c) for c in standing(context, self.E.known)]
            self.kept = {}
            self.text, self.lead = (context, len(context))
            return
        st = standing(self.text, self.E.known)
        if sum((k == self.E.SPACE or k == self.E.BREAK for k in self.keys)) != st.count(' ') + st.count('\n'):
            n = 0
        seps, i = (st.count(' ', 0, n) + st.count('\n', 0, n), 0)
        for _ in range(seps):
            while self.keys[i] not in (self.E.SPACE, self.E.BREAK):
                i += 1
            i += 1
        rest = standing(context[n:], self.E.known)
        self.keys = self.keys[:i] + [self._key(c) for c in rest]
        self.kept = {p: ms for p, ms in self.kept.items() if p < i}
        self.text = context

    def _key(self, c):
        return self.E.SPACE if c == ' ' else self.E.BREAK if c == '\n' else self.E.known(c)

    def cut(self):
        t = self.text[:self.lead]
        j = max(t.rfind(' '), t.rfind('\n')) + 1
        if len(t) - j > JOIN_MAX:
            return len(t)
        while j and t[j - 1] in ' \n':
            j -= 1
        return j

def _window(old, new):
    probe = new[:WINDOW_PROBE]
    if len(probe) < WINDOW_PROBE:
        return 0
    k = old.find(probe, 1)
    while k != -1 and len(old) - k > len(old) // 2:
        if new.startswith(old[k:]):
            return k
        k = old.find(probe, k + 1)
    return 0

def _leads(E):
    f = getattr(E, 'leads', None)
    return f is not None and bool(f())

def _lead(r):
    if not _leads(_engine):
        return (r.keys, r.text, 0)
    j = r.cut()
    _engine.lead(r.text[:j])
    return (r.keys[j:] if j else r.keys, r.text[j:], j)

def _session(recent):
    global _recent, _skip
    if recent is None or recent == _recent:
        return
    old, new = (_recent, recent)
    k = 0
    if old:
        for k in range(min(len(old), len(new)), -1, -1):
            if k == 0 or old[-k:] == new[:k]:
                break
    elif _skip is not None:
        from homerow.sentence import after
        k = after(new, _skip)
    _skip = None
    more = new[k:]
    _recent = list(recent)
    if more:
        _engine.said(' '.join(more))

def _start(run, recent, kind):
    global _run
    _retype_close(_run[1] if _run is not None else None)
    _session(recent)
    lv = getattr(_engine, 'live', None)
    if lv is not None and hasattr(lv, 'set_against'):
        lv.set_against([], [])
    if lv is not None and getattr(lv, 'taus', None) is not None:
        lv.taus = None
    _run = (run, Run(_engine))
    _run[1].kind = kind
    if hasattr(_engine, 'line'):
        _engine.line(_app, kind, _sites)

def _ask(typed, fixed, context, caps, recent, run, kind=None, enter=False):
    if not plain(typed):
        return None
    if _hands is None:
        codes = codes_of(typed, fixed, caps, _engine)
        if codes is None:
            return None
    elif _union() is None:
        return None
    if _run is None or run != _run[0] or (not context and _run[1].text and (len(typed) <= 1)) or (_run[1].ready_for is not None and (not _run[1].typed) and (_run[1].ready_for != (_app, kind))):
        _start(run, recent, kind)
    r = _run[1]
    U = _set_marks(_hands is not None or getattr(r, 'marked', False))
    if U is not None:
        codes = codes_marked(typed, fixed, caps, _engine, _hands or {}, U)
        if codes is None:
            return None
        if not getattr(r, 'marked', False):
            r.marked = True
            r.keys[:] = U.remap(r.keys)
            r.codes = U.remap(r.codes)
    if kind is not None and r.kind is None and (not enter):
        r.kind, r.again = (kind, True)
        if hasattr(_engine, 'line'):
            _engine.line(_app, kind, _sites)
    if len(context) > KEEP_LINE:
        return None
    r.freeze(context)
    return (r, codes)

def _set_marks(marks):
    live = getattr(_engine, 'live', None)
    U = _union() if marks else None
    if live is not None and hasattr(live, 'hk'):
        live.hk = U
    return U

def _union():
    live = getattr(_engine, 'live', None)
    if live is None:
        return None
    U = getattr(live, 'union', None)
    make = getattr(live, 'union_make', None)
    if U is None and make is not None:
        live.union_make = None
        U = live.union = make()
        import gc
        gc.collect()
        gc.freeze()
    return U

def takes_hands():
    live = getattr(_open(), 'live', None)
    return getattr(live, 'union', None) is not None or getattr(live, 'union_make', None) is not None

def _read(typed, fixed, context, caps, recent, run, kind=None, enter=False):
    a = _ask(typed, fixed, context or '', caps, recent, run, kind, enter)
    if a is None:
        return None
    r, codes = a
    ag, near = (tuple(_against or ()), _close(typed))
    if typed == r.typed and codes == r.codes and (r.at == r.text) and (not r.again) and (ag == r.ag) and (near == r.near):
        return r.shown
    again, r.again = (r.again, False)
    if not getattr(r, 'marked', False):
        _retype_seen(r, typed, context or '')
    lk, lt, j = _lead(r)
    lv = getattr(_engine, 'live', None)
    if lv is not None and hasattr(lv, 'set_against'):
        lv.set_against([(len(lk) + s, len(lk) + e, t) for s, e, t in _against or ()], list(lk) + list(codes))
    n, was = (len(codes), list(lk))
    r.line_near = {**{j + len(lk) - p + n: ms for p, ms in r.kept.items() if p >= j}, **{n - i: ms for i, ms in near.items()}}
    if r.line_near:
        lv.close_keys(was + list(codes), r.line_near)
    elif getattr(lv, 'taus', None) is not None and (not _ctx_timing()):
        lv.taus = None
    if not enter and (not again) and hasattr(_engine, 'late'):
        _engine.late(lk, lt, codes)
    if lv is not None and _ctx_timing():
        lv.taus = _line_taus(r, list(lk) + list(codes))
    try:
        text = _engine.read(lk, lt, codes)
    finally:
        if r.line_near:
            lv.near = None
    if j:
        r.keys[j:] = lk
    if r.kept and lk != was:
        d, q = (len(lk) - len(was), j + 1)
        r.kept = {p + d: ms for p, ms in r.kept.items() if p >= q and p + d >= q and (lk[p + d - q:] == was[p - q:])}
    if text is None:
        return None
    r.two = r.two or len(words(text)) != len(words(typed))
    po = _person() if not getattr(r, 'marked', False) else None
    if getattr(r, 'marked', False):
        pass
    elif RETYPE or po is not None:
        r.full = list(r.keys) + list(codes)
        r.rt.after(r.text + text)
    elif _sc is not None:
        r.rt.after(r.text + text)
    if _words is not None and (not getattr(r, 'marked', False)):
        _words_do(lambda: r.rt.see(r.text + text))
    if po is not None:
        try:
            _online_words(po, r)
        except Exception as e:
            _po_stop(e)
    if caps:
        text = _capitals(typed, text, caps)
    r.typed, r.codes, r.shown, r.at, r.ag, r.near = (typed, codes, text, r.text, ag, near)
    return text

def _capitals(typed, text, caps):
    caps, out, at = (set(caps), [], 0)
    for (sep, k), (_, w) in zip(words(typed), words_for(typed, text)):
        a = at + len(sep)
        home = [i for i in range(a, a + len(k)) if typed[i] in HOME_KEYS]
        out.append(sep + (w.upper() if home and all((i in caps for i in home)) else w))
        at = a + len(k)
    return ''.join(out)

def ours(context_kind=None, exact_shift=None):
    return _open() is not None

def _marks(on):
    SD = sys.modules.get('homerow.sentence.search')
    if SD is None:
        if not on:
            return
        from homerow.sentence import search as SD
    live = getattr(_engine, 'live', None)
    if SD.MARKS != bool(on):
        SD.MARKS = bool(on)
        if live is not None:
            live._w.clear()
            live.states.clear()
            live.job = live.other = None

def _splits(on):
    live = getattr(_engine, 'live', None)
    if live is not None and live.joined != bool(on):
        live.joined = bool(on)
        live._w.clear()
        live.states.clear()
        live.job = live.other = None

def _anew():
    global _run, _typing
    _run, _typing = (None, None)
    if _engine is not None:
        _engine.front = None

def _anew_after_error(fn):

    @functools.wraps(fn)
    def read(*a, **k):
        try:
            return fn(*a, **k)
        except Exception:
            _anew()
            raise
    return read

@_anew_after_error
def decode(typed, fixed=None, slips=False, live=False, recent=None, exact_shift=None, run=None, context='', context_kind=None, context_app=None, caps=None, split=False, key_t=None, mark_slips=False, against=None, hands=None, pause_line=False, pause_shown=False, gaps=None):
    global _sc_t, _sc_idle, _sc_done, _sc_in, _against, _hands, _pause_line, _gaps
    _sc_in = True
    _against, _gaps = (against, gaps)
    _hands = hands or None
    _pause_line = pause_line is True
    lv = getattr(_engine, 'live', None)
    if pause_shown is True and getattr(lv, 'offered', None):
        lv._at_space = lv.offered
    if lv is not None and getattr(lv, 'offered', None):
        lv.offered = None
    if _po_due:
        _online_refresh()
    if _slips() is not None:
        if isinstance(key_t, (int, float)) and (not isinstance(key_t, bool)):
            _sc_t = (float(key_t), 'app')
        else:
            _sc_t = (time.monotonic(), 'here') if _sc_idle else None
    try:
        _marks(mark_slips)
        if slips:
            _splits(split)
        a = (typed, fixed, slips, live, recent, exact_shift, run, context, context_kind, context_app, caps)
        if _times is not None and typed:
            return _times.request('E' if typed[-1] == '\n' else 'S' if typed[-1] == ' ' else 'L', _decode, *a)
        return _decode(*a)
    finally:
        _sc_idle, _sc_done, _sc_t, _sc_in = (False, _sc_t, None, False)

@_anew_after_error
def ready(recent=None, run=None, context_kind=None, context_app=None, context=''):
    if not (ours(context_kind, True) and hasattr(_engine, 'ready')):
        return
    _set_marks(None)
    if _run is not None and run == _run[0] and (_run[1].typed or (_run[1].text and _run[1].ready_for is None)):
        return
    r = _run[1] if _run is not None and run == _run[0] else None
    if r is None or not context or r.ready_for != (context_app, context_kind) or (recent != _recent):
        _app_is(context_app)
        _start(run, recent, context_kind)
        _engine.ready()
        r = _run[1]
    r.ready_for = (context_app, context_kind)
    if context and len(context) <= KEEP_LINE and (context != r.text):
        r.freeze(context)
        j = r.cut() if _leads(_engine) else 0
        if j:
            _engine.lead(r.text[:j], now=False)
        else:
            _engine.read(r.keys, r.text, [])

def sites(s):
    global _sites
    _sites = s

def takes_names():
    return getattr(_open(), 'told', None) is not None

def names(xs, part=0, more=False):
    e = _open()
    if xs or part or more:
        return e.told.take(xs, part, more)
    if e.holds_names():
        _retype_close(_run[1] if _run is not None else None)
        _anew()
        e.drop_names()
    return True

def _app_is(context_app):
    global _app
    _app = context_app
    if _engine is not None and hasattr(_engine, 'note'):
        _engine.note(context_app)

def _decode(typed, fixed, slips, live, recent, exact_shift, run, context, context_kind, context_app, caps):
    global _typing
    _typing = None
    if typed and ours(context_kind, exact_shift):
        _app_is(context_app)
        if typed.endswith('\n'):
            n = len(typed) - 1
            f = {i: v for i, v in (fixed or {}).items() if int(i) < n} if fixed else fixed
            out = _read(typed[:-1], f, context, [i for i in caps if i < n] if caps else caps, recent, run, context_kind, enter=True) if n else ''
            if out is not None:
                return out + '\n'
        else:
            out = _read(typed, fixed, context, caps, recent, run, context_kind)
            if out is not None:
                if live and slips and (not caps) and (context_kind != 'launcher') and (context_kind != 'address' or PAUSE_ADDRESS > 0):
                    _typing = typed
                return out
    return typed

@_anew_after_error
def alternatives(typed, start, end, n=6, fixed=None, slips=False, live=False, recent=None, exact_shift=None, run=None, context='', context_kind=None, context_app=None, caps=None, mark_slips=False, against=None, hands=None, gaps=None):
    global _against, _hands, _gaps
    _against, _gaps = (against, gaps)
    _hands = hands or None
    _marks(mark_slips)
    out = []
    if typed and ours(context_kind, exact_shift):
        _app_is(context_app)
        text = _read(typed, fixed, context, caps, recent, run, context_kind)
        if text is not None:
            r = _run[1]
            j = typed.count(' ', 0, start) + typed.count('\n', 0, start)
            w = words_for(typed, text)
            if j < len(w):
                out = [w[j][1]]
                lk, lt, _ = _lead(r)
                st = standing(lt, _engine.known) if j == 0 else ''
                pre = len(st) - max(st.rfind(' '), st.rfind('\n')) - 1
                for x in _engine.others(lk, lt, r.codes, j, n):
                    if pre:
                        if len(x) <= pre:
                            continue
                        x = x[pre:]
                    if caps:
                        x = _capitals(typed, ' '.join([y for _, y in w[:j]] + [x]), caps).split(' ')[-1]
                    if x not in out:
                        out.append(x)
    return out[:n]

@_anew_after_error
def next_lines(typed, shown, fixed=None, slips=False, live=False, recent=None, exact_shift=None, run=None, context='', context_kind=None, context_app=None, caps=None, split=False, mark_slips=False, against=None, hands=None, gaps=None):
    global _against, _hands, _gaps
    _against, _gaps = (against, gaps)
    _hands = hands or None
    _marks(mark_slips)
    if not typed or not ours(context_kind, exact_shift):
        return []
    _app_is(context_app)
    context, r, at = (context or '', _run[1] if _run is not None and _run[0] == run else None, None)
    if r is not None and r.typed and (r.at == r.text) and typed.endswith(r.typed):
        n = len(typed) - len(r.typed)
        at = _place(typed, shown, n)
        if at is not None and (not (context + shown[:at]).endswith(r.text)):
            at = None
    if at is None:
        if slips:
            _splits(split)
        if _read(typed, fixed, context, caps, recent, run, context_kind) is None:
            return []
        r, n, at = (_run[1], 0, 0)
    keys, now = (words(r.typed), words_for(r.typed, shown[at:]))
    lk, lt, _ = _lead(r)
    lines = _engine.finished(lk, lt, r.codes) if len(now) == len(keys) else []
    put_in = getattr(_engine, 'edge_mark', None)
    out = {}
    for text, score in lines:
        if caps:
            text = _capitals(r.typed, text, [i - n for i in caps if i >= n])
        got, a, change = (words_for(r.typed, text), n, [])
        if len(got) != len(keys):
            continue
        for (sep, k), (_, old), (_, new) in zip(keys, now, got):
            a, b = (a + len(sep), a + len(sep) + len(k))
            if new != old:
                change.append((a, b, new))
            a = b
        if change and (not (put_in is not None and any((put_in(r.codes[a - n:b - n], new) for a, b, new in change)))):
            out.setdefault(tuple(change), lines[0][1] - score)
    return [(gap, list(change)) for change, gap in out.items()]

def set_waiting(fn):
    try:
        from homerow.sentence import live as LV
    except Exception:
        return
    LV.WAITING = fn

def after_sleep():
    if _engine is None or os.environ.get('HOMEROW_SENT_WARM', '1') in ('', '0'):
        return
    warm = getattr(_engine, 'warm', None)
    if warm is not None:
        warm()

def idle():
    global _sc_idle
    _sc_idle = True
    if _po_due:
        _online_refresh()
    if _sc is not None:
        _sc.save()
    if _keeper is not None and _keeper.due:
        _keeper.cap()
        return True
    if _words is not None and _words.waits():
        _words_do(_words.step)
        return True
    if _engine is None:
        return False
    if _times.idle(_engine.idle) if _times is not None else _engine.idle():
        return True
    return _retype_idle()

def wake_fd():
    R = getattr(_engine, 'reply', None) if _engine is not None else None
    return getattr(R, 'wake_r', None)

def woken():
    R = getattr(_engine, 'reply', None) if _engine is not None else None
    if R is not None and hasattr(R, 'woken'):
        R.woken()

def learn(text, corrected=None, ended=True):
    if corrected and _engine is not None:
        _engine.corrected(text, corrected)
    from homerow import record as REC
    at = getattr(_engine, 'place', None)
    REC.add(text, corrected, ended, next((k for k, p in getattr(_engine, 'places', {}).items() if p is at), None))
    return []

def _kind_now():
    kind = _run[1].kind if _run is not None else None
    if kind == 'address':
        return kind
    from homerow.kinds import source_of
    of = source_of(kind, _app)
    return None if of == 'search' and kind is None else of

def learn_file():
    return _keeper is not None

def forget():
    global _run, _recent
    _retype_close(None)
    _run, _recent = (None, [])
    if _engine is not None:
        _engine.forget()
