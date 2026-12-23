# The decoder's slip readings with the slip model by context in place of the table's rates by column. Two keys that land
# less than 40 ms apart are read as public typists' were at that gap (sliporder.json): swapped, or one of them too many.
import bisect
import json
import math
import os
import zlib
import numpy as np
from homerow.sentence import slipctx as SC
from homerow.sentence import sliptab as ST
from homerow.sentence.sliptab import DELK, SUBK, ctx_at
SUBN, SUBM, SUBF, DEL, DELD, SWAP, INSD, INSSC, INSN, INSM, INSF = range(11)
PK = '01123744566'
END, SAME, SPACE, START, OTHER, UNKNOWN = (SC.END, SC.SAME, SC.SPACE, SC.START, SC.OTHER, SC.UNKNOWN)
NC, NPL, NP, NT = (SC.NC, SC.NPL, SC.NP, SC.NT)
ONE = (1.0,) * 11

def rel(a, b):
    if abs(a - b) == 1 and (a < 5) == (b < 5):
        return 0
    return 1 if a + b == 9 else 2
NEAR = tuple((tuple((b for b in range(10) if b != a and rel(a, b) == 0)) for a in range(10)))

def place(i, n):
    return 3 if n == 1 else 0 if i == 0 else 2 if i == n - 1 else 1

def ins_sets(nb):
    D = frozenset(nb)
    N = frozenset((k for q in nb for k in NEAR[q])) - D
    M = frozenset((9 - q for q in nb)) - D - N
    F = frozenset(range(10)) - D - N - M
    return (D, N, M, F)

class Gaps:

    def __init__(self, path=None):
        with open(path or os.path.join(SC.HERE, 'slipgap.json'), encoding='utf-8') as f:
            d = json.load(f)
        self.edges = [math.log(float(x)) for x in d['edges']]
        self.n = len(self.edges) + 1
        for k in ('before', 'after'):
            g = d[k]
            if len(g) != 4 or any((len(w) != self.n or any((len(r) != 11 for r in w)) for w in g)):
                raise ValueError('slipgap.json: %s is not 4 x %d x 11 ratios' % (k, self.n))
        self.before, self.after = ([[tuple(map(float, r)) for r in w] + [ONE] for w in d[k]] for k in ('before', 'after'))
        self.centres = [float(x) for x in d['centres']]
        self.pair, self.strength = ([[float(x) for x in r] for r in d['pair']], float(d['pair_strength']))
        self.memo = {}

    def step(self, gap, median, own=0.0):
        if gap is None or not median or gap < 0:
            return self.n
        return bisect.bisect_right(self.edges, math.log(max(gap, 0.001) / median) - own)

    def own_pairs(self, pairs):
        n, s = ([[0] * 10 for _ in range(10)], [[0.0] * 10 for _ in range(10)])
        for k, v in pairs.items():
            if len(k) == 3 and k.isdigit() and (int(k[2]) < len(self.centres)):
                a, b = (int(k[0]), int(k[1]))
                n[a][b] += v
                s[a][b] += v * self.centres[int(k[2])]
        return [[(s[a][b] - n[a][b] * self.pair[a][b]) / (n[a][b] + self.strength) for b in range(10)] for a in range(10)]

    @staticmethod
    def where(j, n):
        return 3 if j >= n else 0 if j == 0 else 2 if j == n - 1 else 1

    def at(self, j, n, F):
        k = (self.where(j, n), F[j], self.where(j + 1, n) if j < n else 4, F[j + 1] if j < n else self.n)
        r = self.memo.get(k)
        if r is None:
            a = self.before[k[0]][k[1]]
            b = self.after[k[2]][k[3]] if k[2] < 4 else ONE
            r = self.memo[k] = tuple((x * y for x, y in zip(a, b)))
        return r
APART = 40
TOGETHER = 30
SMASH_MAX, SMASH_READINGS, SMASH_LEAST = (6, 150, 1e-08)

def close_ms(gap):
    return int(gap * 1000.0) if gap is not None and 0.0 <= gap * 1000.0 < APART else None

def line_gaps(codes, by, K0, seps):
    n = len(codes)
    ends = [p for p, t in enumerate(codes) if t in seps] + [n]
    starts, out = ([0] + [p + 1 for p in ends[:-1]], [None] * len(ends))
    for d, ms in by.items():
        p = n - d
        if 0 < p < n and all((K0 <= t < K0 + 20 for t in codes[p - 1:p + 1])):
            w = bisect.bisect_right(starts, p) - 1
            out[w] = out[w] or [None] * (ends[w] - starts[w])
            out[w][p - starts[w]] = ms
    return [w and tuple(w) for w in (out if ends[0] else out[1:])]

def orders(m):
    out = set()
    for i in range(m):
        for j in range(m):
            if abs(i - j) > 1:
                a, b = (list(range(m)), list(range(m)))
                a.insert(j, a.pop(i))
                b[i], b[j] = (b[j], b[i])
                out |= {tuple(a), tuple(b)}
    return [(o, [(y, x) for a, x in enumerate(o) for y in o[a + 1:] if x > y]) for o in sorted(out)]
ORDERS = {m: orders(m) for m in range(3, SMASH_MAX + 1)}

class Order:
    LIES = ('next', 'hand', 'other')

    def __init__(self, path=None):
        path = path or os.path.join(SC.HERE, 'sliporder.json')
        with open(path, encoding='utf-8') as f:
            d = json.load(f)
        self.under = [float(x) for x in d['under_ms']]
        n = len(self.under) + 1
        row = lambda k, name: [float(x) for x in d[k][name]]
        a, b = ([row(k, x) for k in self.LIES] for x in ('in_order', 'swapped'))
        e, places = ([row('next', x) for x in ('extra_after', 'extra_before')], float(d['next']['places']))
        if self.under != sorted(set(self.under)) or self.under[0] <= 0 or self.under[-1] != APART or any((len(r) != n for r in a + b + e)):
            raise ValueError('%s: its steps do not go up to %d ms' % (path, APART))
        if not all((1 <= x < math.inf for r in a for x in r)) or not places >= 1 or any((not 0 <= x < math.inf for r in b + e for x in r)):
            raise ValueError('%s: not counts' % path)
        self.swapped = [[y / x for x, y in zip(*r)] for r in zip(a, b)]
        self.after, self.before = ([x / places * sum(a[0]) / y for x, y in zip(r, a[0])] for r in e)
        if not all((x < 1.0 for r in self.swapped + [self.after, self.before] for x in r)):
            raise ValueError('%s: a slip as likely as none' % path)
        self.id = zlib.crc32(json.dumps([self.under, a, b, e, places]).encode())

    @staticmethod
    def lie(a, b):
        return 0 if abs(a - b) == 1 else 1 if (a < 5) == (b < 5) else 2

    def step(self, ms):
        return next((len(self.under) - i for i, u in enumerate(self.under) if ms < u), 0)

    def swap(self, a, b, ms):
        return self.swapped[self.lie(a, b)][self.step(ms)] if a != b else 0.0

class WhichKey:

    def __init__(self, path=None):
        with open(path or os.path.join(SC.HERE, 'slipwhich.json'), 'rb') as f:
            raw = f.read()
        self.id = zlib.crc32(raw)
        d = json.loads(raw.decode('utf-8'))
        R = range(10)
        self.K = [[tuple((b for b in R if b != a and (rel(a, b) == 0) == (g in (0, 2)) and (g != 3 or rel(a, b) == 2))) for a in R] for g in range(4)]
        near, far, mir, en, ef = (d[k] for k in ('near', 'far', 'mirror', 'extra_near', 'extra_far'))
        self.share = [[float(near[a][b] if b in self.K[0][a] else 1.0 if b == 9 - a else far[a][b]) if b != a else 0.0 for b in R] for a in R]
        self.mirror = [float(x) for x in mir]
        other = [[self.mirror[a] if b == 9 - a else (1.0 - self.mirror[a]) * far[a][b] for b in R] for a in R]
        self.q = [[[float(t[a][b]) if b in self.K[g][a] else 0.0 for b in R] for a in R] for g, t in enumerate((near, other, en, ef))]
        self.a = tuple((float(x) for x in d['strength']))
        for g in range(4):
            for a in R:
                if not all((self.q[g][a][b] > 0 for b in self.K[g][a])) or abs(sum(self.q[g][a]) - 1) > 0.001:
                    raise ValueError('slipwhich.json: the shares of group %d at column %d' % (g, a))
                t = sum(self.q[g][a])
                self.q[g][a] = [x / t for x in self.q[g][a]]
        for a in R:
            for k in (0, 2):
                bs = [b for b in R if b != a and rel(a, b) == k]
                t = sum((self.share[a][b] for b in bs))
                for b in bs:
                    self.share[a][b] /= t
        if len(self.a) != 4 or min(self.a) <= 0:
            raise ValueError('slipwhich.json: four strengths')
        self._ins = {}

    def ins(self, g, nb):
        s = self._ins.get((g, nb))
        if s is None:
            S = _ins(set(nb))[1 if g == 2 else 3]
            u = {}
            for b in sorted(S):
                x = [self.q[g][a][b] * len(self.K[g][a]) for a in nb if b in self.K[g][a]]
                u[b] = sum(x) / len(x) if x else 1.0
            t = sum(u.values())
            s = self._ins[g, nb] = {b: x / t for b, x in u.items()}
        return s
INS = {}

def _ins(nb):
    k = tuple(sorted(nb))
    s = INS.get(k)
    if s is None:
        s = INS[k] = ins_sets(nb)
    return s

class Ctx:

    def __init__(self, path=None):
        path = path or os.path.join(SC.HERE, 'slipctx.npz')
        with open(path, 'rb') as f:
            self.version = '%08x' % zlib.crc32(f.read())
        z = np.load(path)
        P = int(z['places']) if 'places' in z.files else 10
        self.nplaces, self.nc, self.np = (P, P + 1, P + 4)
        self.end = self.same = P
        self.space, self.start, self.other = (P + 1, P + 2, P + 3)
        self.cols = str(z['cols']) if 'cols' in z.files else None
        self.rel = None
        if 'rel' in z.files:
            self.rel = tuple((tuple((int(x) for x in row)) for row in z['rel']))
            self.near = tuple((tuple((b for b in range(P) if b != a and self.rel[a][b] == 0)) for a in range(P)))
            self.mirror = tuple((tuple((b for b in range(P) if b != a and self.rel[a][b] == 1)) for a in range(P)))
            self._ins = {}
        NP_ = self.np
        N4 = z['N4'].astype(np.float64)
        a = [float(x) for x in z['alpha']]
        up = lambda N: N.reshape(-1, NP_, SC.NK).sum(1)
        N3 = up(N4)
        N2 = up(N3)
        N1 = up(N2)
        d1 = np.arange(SC.ND * self.nc * NPL)
        grp = d1 // (self.nc * NPL) * 2 + (d1 // NPL % self.nc == self.end)
        N0 = np.stack([N1[grp == r].sum(0) for r in range(4)])
        P0 = (N0 + 0.5) / (N0 + 0.5).sum(1, keepdims=True)
        P1 = (N1 + a[1] * P0[grp]) / (N1.sum(1, keepdims=True) + a[1])
        P2 = (N2 + a[2] * np.repeat(P1, NP_, 0)) / (N2.sum(1, keepdims=True) + a[2])
        P3 = (N3 + a[3] * np.repeat(P2, NP_, 0)) / (N3.sum(1, keepdims=True) + a[3])
        P4 = (N4 + a[4] * np.repeat(P3, NP_, 0)) / (N4.sum(1, keepdims=True) + a[4])
        self.P = [P1[:, 1:].astype(np.float32), P2[:, 1:].astype(np.float32), P3[:, 1:].astype(np.float32), P4[:, 1:].astype(np.float32)]

    def relation(self, a, b):
        return rel(a, b) if self.rel is None else self.rel[a][b]

    def ins(self, nb):
        if self.rel is None:
            return _ins(nb)
        k = tuple(sorted(nb))
        s = self._ins.get(k)
        if s is None:
            D = frozenset(nb)
            N = frozenset((b for q in nb for b in self.near[q])) - D
            M = frozenset((b for q in nb for b in self.mirror[q])) - D - N
            s = self._ins[k] = (D, N, M, frozenset(range(self.nplaces)) - D - N - M)
        return s
_CTX = {}

def load(path=None):
    k = path or ''
    if k not in _CTX:
        _CTX[k] = Ctx(path)
    return _CTX[k]

class CtxTab(ST.Tab):
    ctxd = True

    def __init__(self, T, ctx=None, scale=1.0, timing=True, sc=False, gaps=None, which=None, spaces=None, stay=None, order=None, **kw):
        super().__init__(T, scale=scale, **kw)
        self.C = ctx if ctx is not None else load()
        self.timing, self.sc = (bool(timing), bool(sc))
        self.letters = self.timing and timing != 'space'
        self.gaps = gaps or Gaps() if self.timing else None
        self.table_id = self.id_at(self.scale)
        self._version = self.table_id
        self._rows = {}
        C = self.C
        self.places = range(C.nplaces)
        self.relf = rel if C.rel is None else C.relation
        self.insf = _ins if C.rel is None else C.ins
        self.marks = (7, 8, 9)
        sub = self.sub
        P = C.nplaces
        self.share = [[0.0] * P for _ in range(P)]
        for a in range(P):
            for k in (0, 2):
                bs = [b for b in range(P) if b != a and self.relf(a, b) == k]
                t = sum((sub[a][b] for b in bs))
                for b in bs:
                    self.share[a][b] = sub[a][b] / t if t > 0 else 1.0 / len(bs)
            if C.rel is None:
                self.share[a][9 - a] = 1.0
            else:
                for b in C.mirror[a]:
                    self.share[a][b] = 1.0 / len(C.mirror[a])
        self.mirrored = tuple((True for _ in range(P))) if C.rel is None else tuple((bool(C.mirror[a]) for a in range(P)))
        self.which = which if C.rel is None else None
        if self.which is not None:
            self.share = [list(r) for r in self.which.share]
            self._version = self.table_id + ' w%08x' % self.which.id
        self.spaces = spaces if C.rel is None or C.nplaces == 30 else None
        if spaces is not None:
            if gaps is not None and len(spaces.gap['missed']) != gaps.n + 1:
                raise ValueError("slipspace.json: its gaps are not slipgap.json's steps")
            self._version += ' s%08x' % spaces.id
        self.stay = stay if C.rel is None else None
        if self.stay is not None:
            self._version += ' y%08x' % stay.id
        self.order = order if C.rel is None and (not self.timing) else None
        if self.order is not None:
            self._version += ' o%08x' % order.id

    def id_at(self, s):
        return '%s ctx-%s x%g far%d sc%d' % (self.T.get('version', '?'), self.C.version, s, int(self.far), int(self.sc))

    def _row(self, dn, col, pl, B, j, padded):
        C = self.C
        if j >= 3 or padded:
            p1 = B[j - 1] if j >= 1 else C.start
            p2 = B[j - 2] if j >= 2 else C.start
            p3 = B[j - 3] if j >= 3 else C.start
            d = 3
        else:
            d = j
            p1 = B[j - 1] if j >= 1 else None
            p2 = B[j - 2] if j >= 2 else None
            p3 = None
        if col != C.end and p1 == col:
            p1 = C.same
        i = (dn * C.nc + col) * NPL + pl
        if d >= 1:
            i = i * C.np + p1
            if d >= 2:
                i = i * C.np + p2
                if d >= 3:
                    i = i * C.np + p3
        key = i * 4 + d
        r = self._rows.get(key)
        if r is None:
            if len(self._rows) > 400000:
                self._rows.clear()
            r = self._rows[key] = tuple((float(x) for x in self.C.P[d][i]))
        return r

    def _places(self, B, L, padded, n):
        out = []
        NP_, START_, SAME_ = (self.C.np, self.C.start, self.C.same)
        for i in range(n + 1):
            j = L + i
            if j >= 3 or padded:
                p1 = B[j - 1] if j >= 1 else START_
                p2 = B[j - 2] if j >= 2 else START_
                p3 = B[j - 3] if j >= 3 else START_
                out.append((3, NP_ * NP_ * NP_, (p1 * NP_ + p2) * NP_ + p3, (SAME_ * NP_ + p2) * NP_ + p3, p1))
            elif j == 2:
                out.append((2, NP_ * NP_, B[1] * NP_ + B[0], SAME_ * NP_ + B[0], B[1]))
            elif j == 1:
                out.append((1, NP_, B[0], SAME_, B[0]))
            else:
                out.append((0, 1, 0, 0, None))
        return out

    def _rp(self, dn, col, pl, ps):
        d, mult, tail, ts, p1 = ps
        i = ((dn * self.C.nc + col) * NPL + pl) * mult + (ts if col == p1 else tail)
        key = i * 4 + d
        r = self._rows.get(key)
        if r is None:
            if len(self._rows) > 400000:
                self._rows.clear()
            r = self._rows[key] = tuple((float(x) for x in self.C.P[d][i]))
        return r

    def _setup(self, it, pre, tau):
        kid = self._kid(it)
        OTHER_ = self.C.other
        S = [OTHER_ if v == 111 else v - 48 for v in it.translate(self.symtab)]
        if pre is not None:
            pre = [int(x) for x in pre][-3:]
        B = (pre or []) + S
        L = len(pre) if pre is not None else 0
        padded = pre is not None and (L >= 3 or (L > 0 and pre[0] == self.C.start))
        F = None
        if self.letters and tau is not None and (0 <= len(tau) - len(it) <= 1):
            n = len(it)
            b = [self.gaps.n if j >= len(tau) or tau[j] is None else int(tau[j]) for j in range(n + 1)]
            F = [self.gaps.at(j, n, b) for j in range(n + 1)]
        return (kid, B, L, padded, F)

    def _own_stay(self):
        if self.stay is None:
            return (None, None)
        c = getattr(self._on(), 'stay', None)
        return (c.share, c.space) if c is not None else (self.stay.share, self.stay.space)

    def _exact(self, it, kid, B, L, padded, own=None):
        n = len(it)
        out = []
        sc = self.sc
        PS = self._places(B, L, padded, n)
        for i, a in enumerate(kid):
            if a < 0:
                r = self._rp(0, self.C.end, 4, PS[i])
                self._ins_events(out, i, r, {kid[i - 1]} if i and kid[i - 1] >= 0 else set(), sc, own)
                continue
            dn = 1 if i + 1 < n and kid[i + 1] == a else 0
            r = self._rp(dn, a, place(i, n), PS[i])
            ca = str(a)
            out.append((i, '0' + ca, r[SUBN]))
            sm = r[SUBM] if self.mirrored[a] else 0.0
            out.append((i, '1' + ca, sm + r[SUBF] if own is None else sm * own.fm[a] + r[SUBF] * own.ff[a]))
            if n > 1:
                out.append((i, '2' + ca, r[DEL]))
                out.append((i, '3' + ca, r[DELD]))
            if i + 1 < n and kid[i + 1] >= 0 and (kid[i + 1] != a):
                out.append((i, '7' + ca, r[SWAP]))
            nb = {a}
            if i and kid[i - 1] >= 0:
                nb.add(kid[i - 1])
            self._ins_events(out, i, r, nb, sc, own)
        if n:
            r = self._rp(0, self.C.end, 4, PS[n])
            self._ins_events(out, n, r, {kid[n - 1]} if kid[n - 1] >= 0 else set(), sc, own)
        return out

    def _ins_events(self, out, i, r, nb, sc, own=None):
        D, N, M, F_ = self.insf(nb)
        w = own or self.which
        if w is not None:
            k = tuple(sorted(nb))
            x = r[INSD] + (r[INSSC] if sc else 0.0)
            for b in D:
                out.append((i, '4%d' % b, x / len(D)))
            for g, s, kd in ((2, N, INSN), (3, F_, INSF)):
                if s:
                    for b, q in w.ins(g, k).items():
                        out.append((i, '%d%d' % (g + 3, b), r[kd] * q))
            for b in M:
                out.append((i, '6%d' % b, r[INSM] / len(M)))
            return
        x = r[INSD] + (r[INSSC] if sc else 0.0)
        for b in D:
            out.append((i, '4%d' % b, x / len(D)))
        if N:
            x = r[INSN] / len(N)
            for b in N:
                out.append((i, '5%d' % b, x))
        if M:
            x = r[INSM] / len(M)
            for b in M:
                out.append((i, '6%d' % b, x))
        if F_:
            x = r[INSF] / len(F_)
            for b in F_:
                out.append((i, '6%d' % b, x))

    def mass(self, it, pre=None, tau=None):
        it = bytes(it)
        kid, B, L, padded, _ = self._setup(it, pre, None)
        P = self._on()
        ev = self._exact(it, kid, B, L, padded, getattr(P, 'which', None))
        Y, Z = self._own_stay()
        if Y is not None:
            N, y = (len(it), len(Y[0]) - 1)
            ev = [(i, kc, p * Y[int(kc[0])][min(y, N - i - (0 if kc[0] in '456' else 2 if kc[0] == '7' else 1))]) for i, kc, p in ev]
        if P is None:
            m = sum((p for _, _, p in ev))
        else:
            f = P.factor
            sym = it.translate(self.symtab).decode('latin-1')
            cx = [ctx_at(sym, i) for i in range(len(it) + 1)]
            m = sum((p * f(kc, cx[i]) for i, kc, p in ev))
        m *= self.scale
        if self.spaces is not None and it:
            own, S, N = (self._own_spaces(), self.spaces, len(it))
            a, b = S.after(N)
            if Z is None:
                m += self._sps() * (a * own[0] + S.extra * (N - 1) * own[1] + b * own[2])
            else:
                m += self._sps() * (a * Z['missed'][3] * own[0] + (S.late[min(N, 3) - 1] * Z['late'][3] + (S.early if N > 1 else 0.0)) * own[2] + S.extra * own[1] * sum((Z['extra'][min(len(Z['extra']), j) - 1] for j in range(1, N))))
        return min(0.9, m)

    def _own_spaces(self):
        P = self._on()
        S = getattr(P, 'spaces', None)
        return S.M if S is not None else (self._m0(),) * 3

    def split_readings(self, it, slip=None, tau=None):
        S = self.spaces
        if S is None:
            return super().split_readings(it, slip)
        it = bytes(it)
        n = len(it)
        if n < 2 or n > 24 or self.scale <= 0 or (slip is not None and slip.get('rate', 1) <= 0):
            return []
        s, g = (self._sps() * self._own_spaces()[0], S.gap['missed'])
        t = tau if self.timing and tau is not None and (0 <= len(tau) - n <= 1) else None
        r = lambda i: 1.0 if t is None or t[i] is None else g[int(t[i])]
        z = self._own_stay()[1]
        y = (lambda i: 1.0) if z is None else lambda i: z['missed'][min(n - i, len(z['missed'])) - 1]
        return [(it[:i] + bytes([self.SP]) + it[i:], math.log(s * S.missed[min(i, 3) - 1] * r(i) * y(i))) for i in range(1, n)]

    def joined_readings(self, a, b, slip=None, tau=None):
        S = self.spaces
        if S is None:
            return super().joined_readings(a, b, slip)
        a, b = (bytes(a), bytes(b))
        n = len(a)
        if self.scale <= 0 or (slip is not None and slip.get('rate', 1) <= 0) or (not a) or (not b) or (n + len(b) > 24):
            return []
        t = tau if self.timing and tau is not None and (0 <= len(tau) - n <= 1) else None
        r = lambda k, i: 1.0 if t is None or i >= len(t) or t[i] is None else S.gap[k][int(t[i])]
        own, s, sp = (self._own_spaces(), self._sps(), bytes([self.SP]))
        z = self._own_stay()[1]
        y = (lambda k, j: 1.0) if z is None else lambda k, j: z[k][min(j, len(z[k])) - 1]
        out = [(a + b, math.log(s * S.extra * own[1] * r('extra', n) * y('extra', len(b))))]
        if b[0] >= self.KEY0 and len(b) > 1:
            out.append((a + b[:1] + sp + b[1:], math.log(s * S.early * own[2] * r('early', n))))
        if a[-1] >= self.KEY0 and n > 1:
            out.append((a[:-1] + sp + a[-1:] + b, math.log(s * S.late[min(n - 1, 3) - 1] * own[2] * r('late', n - 1) * y('late', len(b) + 1))))
        return out

    def person_events(self, sym, pre=None, tau=None):
        it = bytes((self.KEY0 + 2 * (ord(c) - 48) if c != 'o' else self.KNOWN + 31 for c in sym))
        kid, B, L, padded, _ = self._setup(it, pre, None)
        out = {}
        for i, kc, p in self._exact(it, kid, B, L, padded):
            if p > 0:
                k = (kc, ctx_at(sym, i))
                out[k] = out.get(k, 0.0) + p
        return out

    def _one(self, it, pre=None, tau=None, smash=True):
        K0 = self.KEY0
        it = bytes(it)
        n, s = (len(it), self.scale)
        O = self.order if tau is not None and len(tau) == len(it) else None
        kid, B, L, padded, F = self._setup(it, pre, tau)
        PS = self._places(B, L, padded, n)
        rp = self._rp
        P = self._on()
        if P is not None:
            pf, memo = (P.factor, P.memo)
            sym = it.translate(self.symtab).decode('latin-1')
            cx = [ctx_at(sym, i) for i in range(n + 1)]
        out = {}
        sc = self.sc
        Y = self._own_stay()[0]
        ym = len(Y[0]) - 1 if Y is not None else 0
        own = getattr(P, 'which', None) or self.which
        share = self.share if own is None else own.share
        places, relf, insf, END_ = (self.places, self.relf, self.insf, self.C.end)

        def add(code, p):
            if p > 0:
                out[code] = out.get(code, 0.0) + p
        caps = any((k >= 0 and (t - K0) % 2 for t, k in zip(it, kid)))
        for i in range(n):
            b = kid[i]
            if b < 0:
                continue
            sh = (it[i] - K0) % 2
            f = F[i] if F is not None else ONE
            pl = place(i, n)
            nxt = kid[i + 1] if i + 1 < n else -2
            for a in places:
                if a == b:
                    continue
                k = relf(a, b)
                if not self.far and k:
                    continue
                r = rp(1 if nxt == a else 0, a, pl, PS[i])
                kd = SUBN + k
                q = r[kd] * f[kd] * share[a][b]
                if Y is not None:
                    q *= Y[0 if k == 0 else 1][min(ym, n - 1 - i)]
                if P is not None:
                    kc = SUBK[k == 0][a]
                    v = memo.get(kc + cx[i])
                    q *= v if v is not None else pf(kc, cx[i])
                add(it[:i] + bytes([K0 + 2 * a + sh]) + it[i + 1:], s * q)
            if nxt >= 0 and nxt != b:
                r = rp(0, nxt, pl, PS[i])
                q = r[SWAP] * f[SWAP]
                if Y is not None:
                    q *= Y[7][min(ym, n - 2 - i)]
                if P is not None:
                    q *= pf('7%d' % nxt, cx[i])
                q *= s
                if O is not None and tau[i + 1] is not None:
                    c, d = (O.swap(b, nxt, tau[i + 1]), (it[i + 1] - K0) % 2)
                    if d == sh:
                        q = max(q, c)
                    else:
                        add(it[:i] + bytes([it[i + 1] + sh - d, it[i] + d - sh]) + it[i + 2:], c)
                add(it[:i] + bytes([it[i + 1], it[i]]) + it[i + 2:], q)
            if n > 1:
                nm = n - 1
                prev = kid[i - 1] if i else -1
                if nxt >= 0:
                    col, pl2 = (nxt, place(i, nm))
                    dn = 1 if i + 2 < n and kid[i + 2] == nxt else 0
                else:
                    col, pl2, dn = (END_, 4, 0)
                r = rp(dn, col, pl2, PS[i])
                nb = {x for x in (prev, nxt) if x >= 0}
                D, N, M, F_ = insf(nb)
                if b in D:
                    q, kc = ((r[INSD] * f[INSD] + (r[INSSC] * f[INSSC] if sc else 0.0)) / len(D), '4%d' % b)
                elif own is not None and (b in N or b in F_):
                    g, kd = (2, INSN) if b in N else (3, INSF)
                    q, kc = (r[kd] * f[kd] * own.ins(g, tuple(sorted(nb)))[b], '%d%d' % (g + 3, b))
                elif b in N:
                    q, kc = (r[INSN] * f[INSN] / len(N), '5%d' % b)
                elif b in M:
                    q, kc = (r[INSM] * f[INSM] / len(M), '6%d' % b)
                elif b in F_:
                    q, kc = (r[INSF] * f[INSF] / len(F_), '6%d' % b)
                else:
                    q, kc = (0.0, None)
                if Y is not None and kc is not None:
                    q *= Y[int(kc[0])][min(ym, n - 1 - i)]
                if P is not None and kc is not None:
                    q *= pf(kc, cx[i])
                q *= s
                if O is not None:
                    if tau[i] is not None and abs(prev - b) == 1:
                        q = max(q, O.after[O.step(tau[i])])
                    if nxt >= 0 and tau[i + 1] is not None and (abs(nxt - b) == 1):
                        c, d = (O.before[O.step(tau[i + 1])], (it[i + 1] - K0) % 2)
                        if sh and (not d):
                            add(it[:i] + bytes([it[i + 1] + 1]) + it[i + 2:], c)
                        else:
                            q = max(q, c)
                add(it[:i] + it[i + 1:], q)
        nm, NPL_ = (n + 1, len(places))
        terms = [None] * (nm * NPL_)
        for j in range(nm):
            for k in places:
                for sh in (0, 1) if caps or j == 0 else (0,):
                    c = K0 + 2 * k + sh
                    if j and it[j - 1] == c:
                        continue
                    e = j
                    while e < n and it[e] == c:
                        e += 1
                    p = 0.0
                    for q in range(j, e + 1):
                        t = terms[q * NPL_ + k]
                        if t is None:
                            dn = 1 if q < n and kid[q] == k else 0
                            r = rp(dn, k, place(q, nm), PS[q])
                            f = F[q] if F is not None else ONE
                            a, d = (r[DEL] * f[DEL], r[DELD] * f[DELD])
                            if Y is not None:
                                a *= Y[2][min(ym, n - q)]
                                d *= Y[3][min(ym, n - q)]
                            if P is not None:
                                kc = DELK[0][k]
                                v = memo.get(kc + cx[q])
                                a *= v if v is not None else pf(kc, cx[q])
                                kc = DELK[1][k]
                                v = memo.get(kc + cx[q])
                                d *= v if v is not None else pf(kc, cx[q])
                            t = terms[q * NPL_ + k] = (a + d) * s
                        p += t
                    add(it[:j] + bytes([c]) + it[j:], p)
        for m in range(min(4, n) if self.spell else 0):
            if m and kid[n - m] not in self.marks:
                break
            for code, rr in self.spell.get(bytes((k if k >= 0 else 255 for k in kid[:n - m])), ()):
                c = bytearray(code)
                if kid[0] >= 0 and K0 <= c[0] < self.KNOWN:
                    c[0] += (it[0] - K0) % 2
                add(bytes(c) + it[n - m:], rr)
        if O is not None and smash:
            for code, p in self._smashes(it, kid, tau).items():
                add(code, p)
        out.pop(it, None)
        return out

    def _smashes(self, it, kid, tau):
        n, K0, O, got = (len(it), self.KEY0, self.order, [])
        two = [(i, O.swap(kid[i], kid[i + 1], tau[i + 1])) for i in range(n - 1) if tau[i + 1] is not None]
        for x, (i, c) in enumerate(two):
            got += [(c * d, [*range(i), i + 1, i, *range(i + 2, j), j + 1, j, *range(j + 2, n)]) for j, d in two[x + 1:] if j > i + 1]
        j = 0
        while j < n:
            k, t = (j, [0])
            while k + 1 < n and tau[k + 1] is not None and (tau[k + 1] < TOGETHER):
                k += 1
                t.append(t[-1] + tau[k])
            if 3 <= len(t) <= SMASH_MAX:
                w = [[O.swap(kid[j + a], kid[j + b], t[b] - t[a]) if a < b else 0.0 for b in range(len(t))] for a in range(len(t))]
                for o, turned in ORDERS[len(t)]:
                    c = 1.0
                    for a, b in turned:
                        c *= w[a][b]
                    got.append((c, [*range(j), *(j + a for a in o), *range(k + 1, n)]))
            j = k + 1
        out = {}
        for c, o in sorted((x for x in got if x[0] >= SMASH_LEAST), key=lambda x: -x[0])[:SMASH_READINGS]:
            code = bytes((v if kid[a] < 0 else K0 + 2 * kid[o[a]] + (v - K0) % 2 for a, v in enumerate(it)))
            out[code] = out.get(code, 0.0) + c
        return out

    def readings(self, it, slip=None, maxslip=None, exact=False, pre=None, tau=None):
        pre = pre if pre is not None else getattr(it, 'pre', None)
        tau = tau if tau is not None else getattr(it, 'tau', None)
        it = bytes(it)
        n = len(it)
        off = self.scale <= 0 or (slip is not None and slip.get('rate', 1) <= 0)
        if off or not 0 < n <= (maxslip or self.maxslip) or (not any((k >= 0 for k in self._kid(it)))):
            return [(it, 0.0)]
        e = math.log1p(-min(0.9, self.mass(it, pre, tau) + self.spelt_share(it)))
        if exact:
            return [(it, e)]
        return [(it, e)] + [(c, math.log(p)) for c, p in self._one(it, pre, tau).items()]

    def rare_readings(self, it, slip=None, pre=None, tau=None):
        g = self.rare_parts(it, slip, pre, tau)
        while True:
            try:
                next(g)
            except StopIteration as e:
                return e.value

    def rare_parts(self, it, slip=None, pre=None, tau=None):
        pre = pre if pre is not None else getattr(it, 'pre', None)
        tau = tau if tau is not None else getattr(it, 'tau', None)
        it = bytes(it)
        n = len(it)
        if self.scale <= 0 or (slip is not None and slip.get('rate', 1) <= 0) or (not 3 <= n <= 14):
            return []
        one = self._one(it, pre, tau, smash=False)
        best = {}
        l2 = math.log(self.second)
        for k, (code, p) in enumerate(one.items(), 1):
            if k % ST.PART == 0:
                yield
            if len(code) > n and n < 5:
                continue
            two = self._one(code, pre, None)
            z = sum(two.values())
            if z <= 0:
                continue
            c1 = math.log(p) + l2 - math.log(z)
            for code2, p2 in two.items():
                if len(code2) > n + 1 or (len(code) > n and len(code2) > n):
                    continue
                c = c1 + math.log(p2)
                if best.get(code2, -1e+30) < c:
                    best[code2] = c
        best.pop(it, None)
        if self.order is not None and tau is not None and (len(tau) == n):
            one.update(self._smashes(it, self._kid(it), tau))
        for code in one:
            best.pop(code, None)
        return list(best.items())

def pre_of(words, b, symtab, tab=None):
    C = getattr(tab, 'C', None)
    START_, SPACE_, OTHER_ = (START, SPACE, OTHER) if C is None else (C.start, C.space, C.other)
    out = []
    i = b
    while len(out) < 3:
        if words[i][0] != ' ':
            out.append(START_)
            break
        out.append(SPACE_)
        i -= 1
        if i < 0:
            out.append(START_)
            break
        for t in reversed(bytes(words[i][1])):
            if len(out) >= 3:
                break
            v = symtab[t]
            out.append(OTHER_ if v == 111 else v - 48)
    return tuple(reversed(out[:3]))
