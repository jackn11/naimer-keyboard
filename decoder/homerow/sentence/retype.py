# The line as it was typed, with the words you deleted and typed again, so that a correction is read as one.
from homerow import slips as SL
KINDS = ('neighbour', 'far', 'missed', 'extra', 'doubled', 'swapped', 'space')
WHERE = ('beam', 'list', 'none', 'unread')
GAPS = ('gap2', 'gap6', 'gapmore', 'gapnone', 'gapunread')
NAMES = ('rt_words', 'rt_d0', 'rt_d1', 'rt_d2', 'rt_d0_way', 'rt_mid_d0', 'rt_mid_d1', 'rt_mid_d2') + tuple(('rt_k_' + k for k in KINDS)) + tuple((f'rt_d{d}_{w}' for d in (0, 1) for w in WHERE)) + tuple(('rt_' + g for g in GAPS))
LIST = 12
KEEP = 8
WIDE = (16, 48, 14.0)

def dist(a, b, cap=2):
    if abs(len(a) - len(b)) >= cap:
        return cap
    prev2, prev = (None, list(range(len(b) + 1)))
    for i in range(1, len(a) + 1):
        cur = [i] + [0] * len(b)
        for j in range(1, len(b) + 1):
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] != b[j - 1]))
            if prev2 is not None and i > 1 and (j > 1) and (a[i - 1] == b[j - 2]) and (a[i - 2] == b[j - 1]):
                cur[j] = min(cur[j], prev2[j - 2] + 1)
        prev2, prev = (prev, cur)
    return min(prev[len(b)], cap)

def kind1(o, n):
    if len(o) == len(n):
        d = [i for i in range(len(o)) if o[i] != n[i]]
        if len(d) == 1:
            return 'neighbour' if o[d[0]] in SL.NEIGHBOURS.get(n[d[0]], ()) else 'far'
        if len(d) == 2 and d[1] == d[0] + 1 and (o[d[0]] == n[d[1]]) and (o[d[1]] == n[d[0]]):
            return 'swapped'
        return None
    if len(o) == len(n) + 1:
        extra = [i for i in range(len(o)) if o[:i] + o[i + 1:] == n]
        if not extra:
            return None
        return 'doubled' if any((o[j] == o[i] for i in extra for j in (i - 1, i + 1) if 0 <= j < len(o))) else 'extra'
    if len(o) + 1 == len(n):
        return 'missed' if any((n[:i] + n[i + 1:] == o for i in range(len(n)))) else None
    return None
SEP = (' ', '\n')

def spans(line):
    out, a = ([], None)
    for i, c in enumerate(line + ' '):
        if c in ' \n':
            if a is not None:
                out.append((a, i))
                a = None
        elif a is None:
            a = i
    return out

def align(typed, shown):
    i = j = 0
    out = []
    while i < len(typed) and j < len(shown):
        a, x = (typed[i], shown[j])
        b, y = (typed[i + 1] if i + 1 < len(typed) else None, shown[j + 1] if j + 1 < len(shown) else None)
        di, dj = (1, 1)
        if a != x:
            if y is not None and a == x + y:
                dj = 2
            elif b is not None and a + b == x:
                di = 2
            elif b is not None and y is not None and (a + b == x + y) and (b != y):
                di, dj = (2, 2)
        out.append((i, i + di, j, j + dj))
        i, j = (i + di, j + dj)
    return out if i == len(typed) and j == len(shown) else None

def _words_end(s, m):
    sp = spans(s)
    return sp[m - 1][1] if 0 < m <= len(sp) else len(s) if m > len(sp) else 0

def _times(old, OT, L, t):
    if old is None:
        return [t] if len(L) == 1 else [None] * len(L)
    c = 0
    while c < min(len(old), len(L)) and old[c] == L[c]:
        c += 1
    T = list(OT[:c]) + [None] * (len(L) - c)
    if len(L) == len(old) + 1 and c == len(old):
        T[-1] = t
    elif len(L) > c and t is not None:
        T[-1] = t
    return T

class Attempt:
    __slots__ = ('keys', 'finished', 'touched', 'way', 'shown', 'beam', 'last', 'S0', 'words', 'at', 'times', 'final', 'pre', 'full', 'after', 'space', 'place', 'word', 'seen')

    def __init__(self, keys, finished, touched, times=None, pre='', after=0):
        self.keys, self.finished, self.touched, self.way = (keys, finished, touched, False)
        self.shown, self.beam, self.last, self.S0, self.words, self.at = (None, None, None, None, None, None)
        self.times = times
        self.final = None
        self.pre = pre
        self.full = None
        self.after = after
        self.space = None
        self.place = None
        self.word = None
        self.seen = ()

def readings(S, q):
    out = {}
    for h in S.pool:
        w = h.text.split()
        if len(w) > q:
            x = w[q].lower()
            if x not in out or h.b > out[x]:
                out[x] = h.b
    return out

class Track:

    def __init__(self):
        self.ctx, self.F, self.typed, self.L = ('', '', '', None)
        self.T = []
        self.shown = {}
        self.cut = set()
        self.att = {}
        self.text = ''
        self.first, self.reach = ([], None)
        self.top = None

    def _line(self, typed, context):
        if context != self.ctx:
            old, new = (len(spans(self.ctx)), len(spans(context)))
            if new > old:
                part = self.typed[:_words_end(self.typed, new - old)]
                if self.F and self.F[-1:] not in SEP and (part[:1] not in SEP):
                    self.F += self.ctx[-1:] if self.ctx[-1:] in SEP else ' '
                self.F += part
            elif new < old:
                self.F = self.F[:_words_end(self.F, new)]
            self.ctx = context
        self.typed = typed
        sep = context[-1:] if self.F and self.F[-1:] not in SEP and (typed[:1] not in SEP) and (context[-1:] in SEP) else ''
        return (self.F + sep + typed).lower()

    def seen(self, typed, context, live=None, codes=None, LV=None, t=None):
        L, old = (self._line(typed, context), self.L)
        OT, self.L = (self.T, L)
        self.T = _times(old, OT, L, t)
        if old is None:
            return
        self.cut = {p for p in self.cut if p < len(L) and L[:p + 1] == old[:p + 1]}
        if L.startswith(old):
            if self.top is not None and len(L) > len(old):
                self.cut.add(len(old))
            self._done()
            self.top = None
            return
        if self.top is None:
            self.top = len(old)
        c = 0
        while c < min(len(L), len(old)) and L[c] == old[c]:
            c += 1
        sp = spans(old)
        new = []
        for q, (s, e) in enumerate(sp):
            if e < c:
                continue
            a = self.att.get(q)
            if a is None or (e > c and (not a.touched) and (a.keys != old[s:e])):
                tt = [OT[s - 1] if 0 < s <= len(OT) else None] + [OT[i] if i < len(OT) else None for i in range(s, e)] + [OT[e] if e < len(OT) else t]
                a = self.att[q] = Attempt(old[s:e], e < len(old) and old[e] in ' \n', e > c, tt, old[max(0, s - 3):s], max(0, self.top - e))
                a.seen = tuple(self.shown.get(q, ()))
                new.append(q)
            elif e > c and (not a.touched):
                a.touched = True
            else:
                continue
            if a.touched:
                self.first.append(q)
                self.reach = q if self.reach is None else min(self.reach, q)
        if c < len(old):
            t = [q for q, (s, e) in enumerate(sp) if e > c]
            if t:
                self.reach = t[0] if self.reach is None else min(self.reach, t[0])
        if new and live is not None and (codes is not None):
            self._keep(new, sp, live, codes, LV)

    def _done(self):
        for q in self.first:
            self.att[q].way = self.reach is not None and q > self.reach
        self.first, self.reach = ([], None)

    def _keep(self, new, sp, live, codes, LV):
        ws = LV.words_of_keys(codes)
        done = [w for w in ws[:-1] if w != ('', [])]
        if len(done) + (1 if ws[-1][1] else 0) != len(sp):
            return
        shown = self.text.split()
        key = getattr(live, '_k', None) or LV._key
        last = live.states.get(key(done)) if done else None
        kept = sum((1 for a in self.att.values() if a.S0 is not None))
        for q in new:
            a = self.att[q]
            if not a.finished or q >= len(done) or kept >= KEEP:
                continue
            kept += 1
            S = live.states.get(key(done[:q + 1]))
            a.beam = readings(S, q) or None if S is not None else None
            a.last = set(readings(last, q)) if last is not None else set()
            a.S0 = live.states.get(key(done[:q])) if q else live.root
            a.words, a.at = (done, q)
            a.shown = shown[q].lower() if q < len(shown) else None

    def after(self, text):
        self.text = text

    def see(self, text):
        L = self.L or ''
        sp, sh = (spans(L), text.split())
        if not sp or len(sp) != len(sh):
            return
        q, (s, e) = (len(sp) - 1, sp[-1])
        n = e - s + (1 if e < len(L) else 0)
        x = self.shown.setdefault(q, [])
        for k in [k for k in self.shown if k > q]:
            del self.shown[k]
        del x[n - 1:]
        x += [None] * (n - 1 - len(x)) + [sh[-1]]

    def ended(self):
        self._done()
        att, self.att = (self.att, {})
        if self.L is None:
            return []
        nk = [self.L[s:e] for s, e in spans(self.L)]
        nt = [w.lower() for w in self.text.split()]
        out, shift, gone = ([], 0, set())
        for q in sorted(att):
            a, j = (att[q], q + shift)
            if q in gone or not a.touched or j > len(nk):
                continue
            o, n = (a.keys, nk[j] if j < len(nk) else None)
            nx, pv = (att.get(q + 1), att.get(q - 1))
            n2 = nk[j + 1] if j + 1 < len(nk) else None
            n0 = nk[j - 1] if 1 <= j <= len(nk) else None
            kind = 'space'
            both = lambda x, y: None if x.times is None or y.times is None else x.times[:-1] + y.times
            if pv is not None and n0 is not None and (not pv.touched) and (pv.keys + o == n0):
                d, shift = (1, shift - 1)
                j -= 1
                a.space = ('extra', pv.keys + ' ' + o, n0, both(pv, a))
            elif n is None:
                continue
            elif o == n:
                d, kind = (0, None)
                a.final = n
            elif n2 is not None and o == n + n2:
                d, shift = (1, shift + 1)
                a.space = ('missed', o, n + ' ' + n2, a.times)
            elif nx is not None and o + nx.keys == n:
                d, shift = (1, shift - 1)
                gone.add(q + 1)
                a.space = ('extra', o + ' ' + nx.keys, n, both(a, nx))
            elif nx is not None and n2 is not None and (o + nx.keys == n + n2) or (pv is not None and n0 is not None and (pv.keys + o == n0 + n)):
                d = 1
                if nx is not None and n2 is not None and (o + nx.keys == n + n2):
                    a.space = ('moved', o + ' ' + nx.keys, n + ' ' + n2, both(a, nx))
                elif not pv.touched:
                    a.space = ('moved', pv.keys + ' ' + o, n0 + ' ' + n, both(pv, a))
            elif a.finished:
                a.word = n
                d = dist(o, n)
                kind = kind1(o, n) if d == 1 else None
                a.final = n
            else:
                d, _, k = min(((dist(o, n[:k]), abs(k - len(o)), k) for k in range(len(n) + 1)))
                kind = kind1(o, n[:k]) if d == 1 else None
                a.final, a.full, a.word = (n[:k], len(n), n)
            a.place = j
            out.append((a, d, kind, nt[j] if 0 <= j < len(nt) else None))
        return out

class Counts:

    def __init__(self):
        self.n = dict.fromkeys(NAMES, 0)
        self.wait, self.on = ([], None)

    def add(self, name):
        self.n[name] += 1

    def report(self):
        out, self.n = (self.n, dict.fromkeys(NAMES, 0))
        return out

    def word(self, a, d, kind, fw, wide_ok):
        self.add('rt_words')
        self.add(f'rt_d{min(d, 2)}')
        if not a.finished:
            self.add(f'rt_mid_d{min(d, 2)}')
        if d == 1 and kind:
            self.add('rt_k_' + kind)
        if d > 1:
            return False
        if d == 0 and a.way:
            self.add('rt_d0_way')
            return False
        if not a.finished or a.beam is None or fw is None:
            self._where(d, 'unread')
            if d == 0:
                self.add('rt_gapunread')
            return False
        if fw in a.beam or fw in (a.last or ()):
            self._where(d, 'beam')
            if d == 0 and fw in a.beam:
                self._gap(a.beam.get(a.shown, max(a.beam.values())) - a.beam[fw])
                return False
        if fw in a.beam or fw in (a.last or ()):
            if d == 0 and wide_ok and (a.S0 is not None):
                self.wait.append((a, d, fw, True))
                return True
            if d == 0:
                self.add('rt_gapunread')
            return False
        if wide_ok and a.S0 is not None:
            self.wait.append((a, d, fw, False))
            return True
        self._where(d, 'unread')
        if d == 0:
            self.add('rt_gapunread')
        return False

    def _where(self, d, w):
        self.add(f'rt_d{d}_{w}')

    def _gap(self, g):
        self.add('rt_gap2' if g < 2 else 'rt_gap6' if g <= 6 else 'rt_gapmore')

    def wide_done(self, a, d, fw, placed, S1):
        best, order = ({}, [])
        for h in S1.pool:
            w = h.text.split()
            if len(w) > a.at:
                x = w[a.at].lower()
                if x not in best:
                    order.append(x)
                if x not in best or h.b > best[x]:
                    best[x] = h.b
        if not placed:
            self._where(d, 'list' if fw in order[:LIST] else 'none')
        if d == 0:
            if fw in best:
                top = best.get(a.shown, max(best.values()))
                self._gap(top - best[fw])
            else:
                self.add('rt_gapnone')

    def drop(self, a, d, fw, placed):
        if not placed:
            self._where(d, 'unread')
        if d == 0:
            self.add('rt_gapunread')
