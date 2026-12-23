# The beam search over readings of the keys: every way to read each word's keys, scored by the model and the slips.
import math
import numpy as np
from homerow import slips as SL
from homerow.keymap import HOME_KEYS, KEY_OF
from homerow.sentence import rows as R
INF = float('inf')
K = 16
_END = R.KEY0 + 2 * len(HOME_KEYS)
KNOWN = 128 if _END <= 128 else 160 if _END <= 160 else _END
assert KNOWN + max((ord(c) for c in KEY_OF)) - 32 < 256, "a certain character's code past 255"
SLIP = dict(rate=0.065, stray=0.18, repeated=0.15, near=0.32, missed=0.18, swapped=0.09, nospace=0.03, xspace=0.02, spswap=0.03, second=0.1)
CODE = {chr(o): R.CHAR0 + o - 32 for o in range(32, 127)}
CODE.update({c: t for c, (t, _) in R.CHAR_TOKEN.items()})
UNKNOWN = bytes((CODE[chr(b - KNOWN + 32)] if KNOWN <= b < KNOWN + 95 else b for b in range(256)))
NEARS = {}
for _k in HOME_KEYS:
    _w = [SL.NEAR_WEIGHT[SL.pair_kind(_k, o)] for o in SL.NEIGHBOURS[_k]]
    for _nb, _x in zip(SL.NEIGHBOURS[_k], _w):
        for _s in (0, 1):
            NEARS.setdefault(R.KEY0 + 2 * R.KEYIDX[_nb] + _s, []).append((R.KEY0 + 2 * R.KEYIDX[_k] + _s, math.log(_x / sum(_w))))
SP = CODE[' ']
LIVE = [k for k in range(len(HOME_KEYS)) if R.CANDS[HOME_KEYS[k], 0] or R.CANDS[HOME_KEYS[k], 1]]

def code_of(s):
    try:
        return bytes((CODE[c] for c in s))
    except KeyError:
        return None
TAKES = True
SLIP_MAX_KEYS, SLIP_MAX_LENGTH, SLIP_MAX_DISTANCE = (40, 2, 2)
STAND = bytes((1 if R.KEY0 <= t < KNOWN and (t - R.KEY0) % 2 or (KNOWN <= t < KNOWN + 95 and R.needs_shift(chr(t - KNOWN + 32))) else 0 for t in range(256)))
HELD = bytes((1 if KNOWN <= t < KNOWN + 95 and (not R.needs_shift(chr(t - KNOWN + 32))) else 0 for t in range(256)))
SHK = bytes((1 if R.KEY0 <= t < KNOWN and (t - R.KEY0) % 2 else 0 for t in range(256)))
MARKS = False
MARK = bytes((1 if HELD[t] and (not chr(t - KNOWN + 32).isalnum()) else 0 for t in range(256)))
STAND_M = bytes((STAND[t] | MARK[t] for t in range(256)))
HELD_M = bytes((HELD[t] & 1 - MARK[t] for t in range(256)))
COLS = bytes((R.KEY0 + 2 * ((t - R.KEY0) // 2) if R.KEY0 <= t < KNOWN else t for t in range(256)))

def _osa(a, b, most):
    i = 0
    while i < len(a) and i < len(b) and (a[i] == b[i]):
        i += 1
    a, b = (a[i:], b[i:])
    j = 0
    while j < len(a) and j < len(b) and (a[-1 - j] == b[-1 - j]):
        j += 1
    if j:
        a, b = (a[:-j], b[:-j])
    if abs(len(a) - len(b)) > most:
        return most + 1
    if not a or not b:
        return max(len(a), len(b))
    before, prev = (None, list(range(len(b) + 1)))
    for i in range(1, len(a) + 1):
        cur = [i] + [0] * len(b)
        for j in range(1, len(b) + 1):
            v = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] != b[j - 1]))
            if i > 1 and j > 1 and (a[i - 1] == b[j - 2]) and (a[i - 2] == b[j - 1]):
                v = min(v, before[j - 2] + 1)
            cur[j] = v
        if min(cur) > most and min(prev) >= most:
            return most + 1
        before, prev = (prev, cur)
    return prev[-1]

def _kept(it, st, code, most, stand=None):
    n, m = (len(it), len(code))
    pl = code.translate(STAND if stand is None else stand)
    prev = row = None
    for i in range(n + 1):
        cur = [most + 1] * (m + 1)
        s = st[i - 1] if i else 0
        for j in range(m + 1):
            v = most + 1 if i or j else 0
            if i and j:
                if s:
                    if code[j - 1] == it[i - 1]:
                        v = row[j - 1]
                elif not pl[j - 1]:
                    v = row[j - 1] + (code[j - 1] != it[i - 1])
            if j and (not pl[j - 1]):
                v = min(v, cur[j - 1] + 1)
            if i and (not s):
                v = min(v, row[j] + 1)
                if i > 1 and j > 1 and (not st[i - 2]) and (not pl[j - 1]) and (not pl[j - 2]) and (code[j - 1] == it[i - 2]) and (code[j - 2] == it[i - 1]):
                    v = min(v, prev[j - 2] + 1)
            cur[j] = v
        prev, row = (row, cur)
    return row[m] <= most
_STAND_A = np.frombuffer(STAND, np.uint8).astype(bool)
_SHK_A = np.frombuffer(SHK, np.uint8).astype(bool)
_COLS_A = np.frombuffer(COLS, np.uint8)

def _dist_many(a, sa, C, L, P, most):
    N, M = C.shape
    INF, W = (most + 1, 2 * most + 1)
    full = np.full(N, INF, np.int8)
    row = np.full((N, W), INF, np.int8)
    for k in range(W):
        j = k - most
        if 0 <= j <= M:
            row[:, k] = np.where(P[:, :j].all(1), min(j, INF), INF) if j else 0
    prev = None
    for i in range(1, len(a) + 1):
        x, s_ = (a[i - 1], sa[i - 1])
        t = np.full((N, W), INF, np.int8)
        for k in range(W):
            j = i + k - most
            if j < 0 or j > M:
                continue
            v = full
            if j >= 1:
                if s_:
                    v = np.where(C[:, j - 1] == x, row[:, k], INF)
                else:
                    v = np.where(P[:, j - 1], row[:, k] + (C[:, j - 1] != x), INF)
            if not s_:
                if k + 1 < W:
                    v = np.minimum(v, row[:, k + 1] + 1)
                if i > 1 and j > 1 and (not sa[i - 2]):
                    two = P[:, j - 1] & P[:, j - 2] & (C[:, j - 1] == a[i - 2]) & (C[:, j - 2] == x)
                    v = np.where(two, np.minimum(v, prev[:, k] + 1), v)
            t[:, k] = v
        for k in range(1, W):
            j = i + k - most
            if 1 <= j <= M:
                t[:, k] = np.minimum(t[:, k], np.where(P[:, j - 1], t[:, k - 1] + 1, INF))
        np.minimum(t, INF, out=t)
        prev, row = (row, t)
    k = L - len(a) + most
    ok = (k >= 0) & (k < W)
    out = np.full(N, INF, np.int8)
    out[ok] = row[np.flatnonzero(ok), k[ok]]
    return out

class Codes:

    def __init__(self, stand, stand_m, held, held_m, shk, cols):
        self.STAND, self.STAND_M, self.HELD, self.HELD_M, self.SHK, self.COLS = (stand, stand_m, held, held_m, shk, cols)
        self.SA = np.frombuffer(stand, np.uint8).astype(bool)
        self.SHKA = np.frombuffer(shk, np.uint8).astype(bool)
        self.COLSA = np.frombuffer(cols, np.uint8)
TEN = Codes(STAND, STAND_M, HELD, HELD_M, SHK, COLS)

def taker(it, tb=None):
    tb = TEN if tb is None else tb
    STAND, STAND_M, HELD, HELD_M, SHK, COLS = (tb.STAND, tb.STAND_M, tb.HELD, tb.HELD_M, tb.SHK, tb.COLS)
    _STAND_A, _SHK_A, _COLS_A = (tb.SA, tb.SHKA, tb.COLSA)
    it = bytes(it)
    n = len(it)
    sts = it.translate(STAND)
    st = it.translate(STAND_M) if MARKS else sts
    known = sum((KNOWN <= t < KNOWN + 95 for t in it))
    none = n > SLIP_MAX_KEYS or b'\x01' in it.translate(HELD_M if MARKS else HELD) or (n and known == n)
    first = sts.count(1) == 1 and sts[0] == 1 and SHK[it[0]] and (known == st.count(1) - sts.count(1))
    plain = not st.count(1)
    sp, cols = (bytes([SP]), it.translate(COLS))

    def ok(code):
        if code == it:
            return True
        m = len(code)
        if sp in code:
            i = code.find(sp)
            return 0 < i < m - 1 and code.count(sp) == 1 and (code[:i] + code[i + 1:] == it)
        if none or not m or abs(m - n) > SLIP_MAX_LENGTH:
            return False
        if plain:
            return b'\x01' not in code.translate(SHK) and _osa(it, code, SLIP_MAX_DISTANCE) <= SLIP_MAX_DISTANCE
        if first and SHK[code[0]] and (b'\x01' not in code[1:].translate(SHK)) and (_osa(cols, code.translate(COLS), SLIP_MAX_DISTANCE) <= SLIP_MAX_DISTANCE):
            return True
        return _kept(it, st, code, SLIP_MAX_DISTANCE, STAND)

    def many(codes):
        N = len(codes)
        if N < 8:
            return [ok(c) for c in codes]
        L = np.fromiter(map(len, codes), np.int64, N)
        M = max(int(L.max()), 1)
        C = np.zeros((N, M), np.uint8)
        C[np.arange(M) < L[:, None]] = np.frombuffer(b''.join(codes), np.uint8)
        res = np.zeros(N, bool)
        if n <= M:
            res |= (L == n) & (C[:, :n] == np.frombuffer(it, np.uint8)).all(1)
        spl = (C == SP).any(1)
        for k in np.flatnonzero(spl).tolist():
            res[k] = ok(codes[k])
        if none:
            return res.tolist()
        may = ~res & ~spl & (L > 0) & (np.abs(L - n) <= SLIP_MAX_LENGTH)
        if not may.any():
            return res.tolist()
        q = np.flatnonzero(may)
        Cq, Lq = (C[q], L[q])
        sh = _SHK_A[Cq] & (np.arange(M) < Lq[:, None])
        ai = np.frombuffer(it, np.uint8)
        if plain:
            w = ~sh.any(1)
            if w.any():
                d = _dist_many(ai, [False] * n, Cq[w], Lq[w], np.ones((int(w.sum()), M), bool), SLIP_MAX_DISTANCE)
                res[q[w]] = d <= SLIP_MAX_DISTANCE
            return res.tolist()
        got = np.zeros(len(q), bool)
        if first:
            w = sh[:, 0] & ~sh[:, 1:].any(1)
            if w.any():
                d = _dist_many(np.frombuffer(cols, np.uint8), [False] * n, _COLS_A[Cq[w]], Lq[w], np.ones((int(w.sum()), M), bool), SLIP_MAX_DISTANCE)
                got[w] = d <= SLIP_MAX_DISTANCE
        stand = _STAND_A[Cq] & (np.arange(M) < Lq[:, None])
        w = ~got & (stand.sum(1) == sts.count(1))
        if w.any():
            d = _dist_many(ai, list(st), Cq[w], Lq[w], ~_STAND_A[Cq[w]], SLIP_MAX_DISTANCE)
            got[w] = d <= SLIP_MAX_DISTANCE
        res[q] = got
        return res.tolist()
    ok.many = many
    return ok
TAB = None

def _ctxd():
    return TAB is not None and getattr(TAB, 'ctxd', False)

def readings(it, slip, maxslip=18, exact=False, pre=None, tau=None):
    if TAB is not None:
        return TAB.readings(it, slip, exact=exact, pre=pre, tau=tau) if _ctxd() else TAB.readings(it, slip, exact=exact)
    it = bytes(it)
    n, r = (len(it), slip['rate'])
    key = [R.KEY0 <= t < KNOWN for t in it]
    out = [(it, math.log(1 - r) if r > 0 else 0.0)]
    if not (r > 0 and 0 < n <= maxslip and any(key)):
        return out
    lg = lambda kind, m: math.log(r * slip[kind] / max(1, m))
    kid = [(t - R.KEY0) // 2 if k else -1 for t, k in zip(it, key)]
    for i in range(n):
        if not key[i]:
            continue
        if n > 1 and (not (i and kid[i - 1] == kid[i])):
            if i + 1 < n and kid[i + 1] == kid[i]:
                out.append((it[:i] + it[i + 1:], lg('repeated', n - 1)))
            else:
                nb = [HOME_KEYS[kid[j]] for j in (i - 1, i + 1) if 0 <= j < n and key[j]]
                if any((HOME_KEYS[kid[i]] in SL.NEIGHBOURS[k] for k in nb)):
                    out.append((it[:i] + it[i + 1:], lg('stray', n - 1) - 0.7))
        for t, x in NEARS.get(it[i], ()):
            out.append((it[:i] + bytes([t]) + it[i + 1:], lg('near', n) + x))
        if i + 1 < n and key[i + 1] and (it[i] != it[i + 1]):
            out.append((it[:i] + bytes([it[i + 1], it[i]]) + it[i + 2:], lg('swapped', n)))
    caps = any((k and (t - R.KEY0) % 2 for t, k in zip(it, key)))
    c = lg('missed', n + 1)
    for i in range(n + 1):
        for k in LIVE:
            for s in (0, 1) if caps or i == 0 else (0,):
                out.append((it[:i] + bytes([R.KEY0 + 2 * k + s]) + it[i:], c))
    return out

def split_readings(it, slip, tau=None):
    if TAB is not None:
        return TAB.split_readings(it, slip, tau) if _ctxd() else TAB.split_readings(it, slip)
    n = len(it)
    if n < 2 or n > 24 or slip['rate'] <= 0:
        return []
    c = math.log(slip['rate'] * slip['nospace'] / (n - 1))
    return [(it[:i] + bytes([SP]) + it[i:], c) for i in range(1, n)]

def joined_readings(a, b, slip, tau=None):
    if TAB is not None:
        return TAB.joined_readings(a, b, slip, tau) if _ctxd() else TAB.joined_readings(a, b, slip)
    r = slip['rate']
    if r <= 0 or not a or (not b) or (len(a) + len(b) > 24):
        return []
    out = [(a + b, math.log(r * slip['xspace']))]
    c, sp = (math.log(r * slip['spswap'] / 2), bytes([SP]))
    if b[0] >= R.KEY0:
        out.append((a + b[:1] + (sp + b[1:] if len(b) > 1 else b''), c))
    if a[-1] >= R.KEY0 and len(a) > 1:
        out.append((a[:-1] + sp + a[-1:] + b, c))
    return out

def rare_readings(it, slip, pre=None, tau=None):
    if TAB is not None:
        return TAB.rare_readings(it, slip, pre, tau) if _ctxd() else TAB.rare_readings(it, slip)
    n, r = (len(it), slip['rate'])
    if r <= 0 or not 3 <= n <= 14:
        return []
    best = {}

    def put(code, c):
        if best.get(code, -INF) < c:
            best[code] = c
    one = readings(it, slip)
    l2 = math.log(slip['second']) - math.log(r)
    miss = math.log(r * slip['missed'] / (n + 1))
    for code, c in one[1:]:
        if len(code) > n and abs(c - miss) < 1e-09 and (n < 5):
            continue
        for code2, c2 in readings(code, slip)[1:]:
            if len(code2) > n + 1 or (len(code) > n and len(code2) > n):
                continue
            put(code2, c + c2 + l2)
    for i in range(n):
        if not R.KEY0 <= it[i] < KNOWN:
            continue
        sh = (it[i] - R.KEY0) % 2
        for k in LIVE:
            t = R.KEY0 + 2 * k + sh
            if t != it[i]:
                put(it[:i] + bytes([t]) + it[i + 1:], math.log(r * slip['near'] / n * 0.1 / (len(LIVE) - 2)))
        if n > 1:
            put(it[:i] + it[i + 1:], math.log(r * slip['stray'] / n * 0.1))
    for code, _ in one:
        best.pop(code, None)
    return list(best.items())

def token_strings(tok, vocab):
    special = set(tok.get_added_tokens_decoder()) if hasattr(tok, 'get_added_tokens_decoder') else set()
    ids = [i for i in range(min(tok.get_vocab_size(), vocab)) if i not in special]
    out = [None] * vocab
    for i, s in zip(ids, tok.decode_batch([[i] for i in ids], skip_special_tokens=False)):
        out[i] = s if s and all((32 <= ord(c) <= 126 or c == '\n' for c in s)) else None
    return out

class Tokens:
    unknown = UNKNOWN

    def __init__(self, tok, V):
        self._index(token_strings(tok, V), code_of)
        self.NL = tok.encode('\n', add_special_tokens=False).ids[0]

    def _index(self, S, code_of):
        self.S = S
        self.by = [{}, {}]
        for i, s in enumerate(S):
            if not s or '\n' in s:
                continue
            sp = s[0] == ' '
            b = s[1:] if sp else s
            if ' ' in b or len(b) > K:
                continue
            c = code_of(b)
            if c is not None:
                self.by[sp].setdefault(c, []).append(i)
                if sp and b:
                    self.by[0].setdefault(bytes([SP]) + c, []).append(i)
        self.by = [{c: np.array(v, np.int64) for c, v in d.items()} for d in self.by]
        self.more = [{c[:k] for c in d for k in range(1, len(c))} for d in self.by]
        self.space = self.by[1].get(b'', np.zeros(0, np.int64))

    def goes_on(self, s, p):
        return (p.translate(UNKNOWN) if max(p) >= KNOWN else p) in self.more[s]

    def breaks(self, tok):
        out, br = (np.full(len(self.S), -1, np.int64), tok.id_to_token(self.NL))
        for i, s in enumerate(self.S):
            if s and (not s[-1].isalnum()) and ('\n' not in s) and s.strip():
                j = tok.token_to_id(tok.id_to_token(i) + br)
                if j is not None and j < len(out):
                    out[i] = j
        return out

    def get(self, s, code):
        a = self.by[s].get(code.translate(UNKNOWN) if max(code) >= KNOWN else code)
        if a is None or max(code) < KNOWN:
            return a
        fixed = [(j + s, chr(b - KNOWN + 32)) for j, b in enumerate(code) if b >= KNOWN]
        a = a[[all((self.S[i][j] == c for j, c in fixed)) for i in a]]
        return a if len(a) else None

class Word:

    def __init__(self, rd, o, T=None):
        n, cost = (np.array([len(c) for c, _ in rd]), np.array([x for _, x in rd]))
        R_, D = (len(rd), int(n.max()))
        W = D // 8 + 1
        A = np.frombuffer(b''.join([c.ljust(8 * W, b'\x00') for c, _ in rd]), np.uint8).reshape(R_, 8 * W)
        k = np.lexsort(A.view('>u8').astype(np.uint64).T[::-1])
        A, n, cost = (A[k, :D], n[k], cost[k])
        new = np.ones((R_, D), bool)
        new[1:] = np.logical_or.accumulate(A[1:] != A[:-1], axis=1)
        new &= np.arange(D) < n[:, None]
        d, r = np.nonzero(new.T)
        at = np.zeros((R_, D + 1), np.int64)
        at[:, 1:] = np.cumsum(new, axis=0) + np.concatenate([[0], np.cumsum(new.sum(0))])[:-1]
        N = len(d) + 1
        self.fin, self.ub, self.heur = (np.full(N, -INF) for _ in range(3))
        np.maximum.at(self.fin, at[np.arange(R_), n], cost)
        for m in range(D):
            i = np.flatnonzero(n > m)
            j = at[i, m]
            b = np.flatnonzero(np.diff(j, prepend=-1))
            self.ub[j[b]] = np.maximum.reduceat(cost[i], b)
            self.heur[j[b]] = np.maximum.reduceat(cost[i] - o.rho * (n[i] - m), b)
        self.fin, self.ub, self.heur = (x.astype(np.float32) for x in (self.fin, self.ub, self.heur))
        self.kid = np.searchsorted(at[r, d], np.arange(N + 1)) + 1
        self.buf, self.at, self.n = (A.tobytes(), np.concatenate([[0], r * D]), np.concatenate([[0], d + 1]))
        self.T, self.ent = (o.T if T is None else T, {})

    def keys(self, j):
        a = int(self.at[j])
        return self.buf[a:a + int(self.n[j])]

    def before(self, keys):
        last = np.frombuffer(self.buf.translate(self.T.unknown), np.uint8)[(self.at + self.n - 1)[1:]]
        up = np.repeat(np.arange(len(self.n)), np.diff(self.kid))
        return [j for j in np.unique(up[np.isin(last, list(keys))]).tolist() if j]

    def entries(self, q, s):
        e = self.ent.get((q, s))
        if e is None:
            toks, nd, n0, on, kid = ([], [], int(self.n[q]), self.T.goes_on, self.kid)
            stack = list(range(kid[q], kid[q + 1]))
            while stack:
                j = stack.pop()
                p = self.keys(j)[n0:]
                if on(s, p):
                    stack.extend(range(kid[j], kid[j + 1]))
                a = self.T.get(s, p)
                if a is not None:
                    toks.append(a)
                    nd.append(np.full(len(a), j, np.int64))
            if s and len(self.T.space):
                toks.append(self.T.space)
                nd.append(np.full(len(self.T.space), q, np.int64))
            t = np.concatenate(toks) if toks else np.zeros(0, np.int64)
            j = np.concatenate(nd) if nd else np.zeros(0, np.int64)
            e = self.ent[q, s] = (t, j, self.fin[j], self.heur[j], self.ub[j])
        return e

class Hyp:
    __slots__ = ('b', 'text', 'lang', 'keys', 'row', 'word', 'node', 'end', 'path', 'cols', 'ub', 'at', 'ws')

    def __init__(self, b, text, lang, keys, row, path, cols, word=None, node=0, end=0, ub=0.0, at=0, ws=()):
        self.b, self.text, self.lang, self.keys, self.row, self.path, self.cols = (b, text, lang, keys, row, path, cols)
        self.word, self.node, self.end, self.ub, self.at, self.ws = (word, node, end, ub, at, ws)

class Line:

    def __init__(self, words, row, o, taus=None):
        keep = [i for i, w in enumerate(words) if w != ('', [])]
        self.words, self.o = ([words[i] for i in keep], o)
        self.taus = [taus[i] if i < len(taus) else None for i in keep] if taus else None
        self.n, self.b, self.active, self.result = (len(self.words), -1, [], None)
        self.pools = {0: [Hyp(0.0, '', 0.0, 0.0, row, (), ())]}
        self.again = False

    def places(self):
        o, t = (self.o, self.taus)
        near = getattr(o, 'close', 0) > o.inner and t and (self.b < len(t)) and (t[self.b] is not None)
        return o.close if near else o.inner

    def hyps(self):
        return [h for p in self.pools.values() for h in p] + self.active

    def ctx(self, b):
        if not _ctxd() or not 0 <= b < len(self.words):
            return (None, None)
        tau = self.taus[b] if self.taus and b < len(self.taus) else None
        hk = getattr(self.o, 'hk', None)
        if hk is not None:
            return (hk.pre(self.words, b), tau)
        from homerow.sentence.slipctxtab import pre_of
        return (pre_of(self.words, b, TAB.symtab, TAB), tau)

    def bar(self, end):
        o, p = (self.o, self.pools.get(end) or [])
        x = max(p[0].b - o.delta, p[o.beam - 1].b if len(p) >= o.beam else -INF) if p else -INF
        if end > self.b + 1:
            q = self.pools.get(self.b + 1)
            if q:
                x = max(x, q[0].b - o.delta)
        return x

    def rare(self):
        if self.b < 0 or self.again or any((h.end == self.b + 1 for h in self.active)):
            return False
        q = self.pools.get(self.b + 1)
        return not q or q[0].b < self.pools[self.b][0].b - self.o.retry

    def ask(self):
        o, rare = (self.o, self.rare())
        out = [(h, h.word, h.node, 0, h.end) for h in self.active]
        if any((h.end == self.b + 1 for h in self.active)):
            return out
        new = []
        if self.b >= 0:
            p, q = (self.pools[self.b], self.pools.get(self.b + 1) or [])
            if rare:
                self.again = True
                w = o.word(self.words[self.b][1], None, True, *self.ctx(self.b))
                if w is not None:
                    new = [(w, self.b + 1)]
            if not new:
                if not q:
                    for h in p:
                        h.b -= 50
                        h.keys -= 50
                        h.text += '?'
                        h.ws = None
                    self.pools[self.b + 1] = p
                del self.pools[self.b]
        if not new:
            self.b += 1
            self.again = False
            k = getattr(o, 'window', 0)
            if k and self.b > k and (len(self.pools[self.b]) > 1):
                p = self.pools[self.b]
                w0 = p[0].text.replace('\n', ' \n').split(' ')
                m = len(w0) - k
                if m > 0:
                    self.pools[self.b] = [h for h in p if h.text.replace('\n', ' \n').split(' ')[:m] == w0[:m]]
            if self.b >= self.n:
                return [(h, None, 0, 3, self.n) for h in self.pools[self.b]]
            new = [(o.word(self.words[self.b][1], None, False, *self.ctx(self.b)), self.b + 1)]
            if self.b + 1 < self.n and self.words[self.b + 1][0] == ' ' and o.joined:
                w = o.word(self.words[self.b][1], self.words[self.b + 1][1], tau=self.ctx(self.b)[1])
                if w is not None:
                    new.append((w, self.b + 2))
        sep = self.words[self.b][0]
        s = 1 if sep == ' ' else 2 if sep == '\n' else 0
        return out + [(h, w, 0, s, e) for w, e in new for h in self.pools[self.b]]

    def rows(self, asks):
        T = self.o.T
        es = []
        for h, w, q, s, _ in asks:
            if s == 3:
                es.append((np.array([T.NL]), np.zeros(1, np.int64), np.zeros(1, np.float32), np.full(1, -INF, np.float32), np.full(1, -INF, np.float32)))
            elif s == 2:
                es.append((np.array([T.NL]), np.zeros(1, np.int64), w.fin[:1], w.heur[:1], w.ub[:1]))
            else:
                es.append(w.entries(q, s))
        n = [len(e[0]) for e in es]
        b = np.repeat(np.array([a[0].b for a in asks], np.float32), n)
        cat = lambda j: np.concatenate([e[j] for e in es])
        return [np.repeat(np.array([a[0].row for a in asks]), n), cat(0), cat(2) + b, cat(3) + b, cat(4) + b, np.repeat(np.arange(len(asks)), n), cat(1)]

    def choose(self, asks, fin, unf):
        o, S, B, inner = (self.o, self.o.T.S, self.b + 1, self.places())
        ends = {a[4] for a in asks} | {B}
        bar = {e: self.bar(e) for e in ends}
        have = {(e, p.text): p.b for e in ends for p in self.pools.get(e) or []}
        pick, text, nf = ({}, set(), dict.fromkeys(ends, 0))
        self.xo = xo = {}
        for s, i, t, x, j, *own in fin:
            h, w, _, _, e = asks[i]
            if e == B and nf[e] == 0 and (s - o.delta > bar[e]):
                bar = {k: max(v, s - o.delta) for k, v in bar.items()}
            if s <= bar[e] or nf[e] >= (o.beam if e == B else o.few):
                continue
            z = (e, h.text + S[t])
            if z in text or have.get(z, -INF) >= s:
                continue
            text.add(z)
            pick[i, t, j] = [x, True]
            xo[id(asks[i]), t, j] = own[0] if own else x
            nf[e] += 1
            if nf[e] >= o.beam:
                bar[e] = max(bar[e], s)
        part, nu, top, had, wait = ({}, dict.fromkeys(ends, 0), {}, set(), [])
        for apart, cs in ((o.apart, unf), (False, wait)):
            for c in cs:
                he, ub, i, t, x, j = c
                h, w, _, _, e = asks[i]
                if he < top.setdefault(e, he) - o.cut:
                    continue
                if nu[e] >= (inner if e == B else 2 * o.few) or ub <= bar[e]:
                    continue
                z = (e, h.text + S[t])
                if part.get(z, 0) >= o.same:
                    continue
                if apart:
                    y = (e, z[1][max(z[1].rfind(' '), z[1].rfind('\n')) + 1:])
                    if y in had:
                        wait.append(c)
                        continue
                    had.add(y)
                part[z] = part.get(z, 0) + 1
                pick.setdefault((i, t, j), [x, False])
                xo.setdefault((id(asks[i]), t, j), x)
                nu[e] += 1
        return [(asks[i], t, x, j, f, asks[i][0].b + o.lam * xo.get((id(asks[i]), t, j), x) + float(asks[i][1].ub[j])) for (i, t, j), (x, f) in pick.items()]

    def take(self, c, row, uid, col):
        (h, w, _, _, end), t, x, j, fin, ub = c
        o = self.o
        xo = getattr(self, 'xo', {}).get((id(c[0]), t, j), x)
        text = h.text + o.T.S[t]
        path, cols = (h.path + (uid,), h.cols + (col,))
        at = h.at if h.word is not None else len(h.text)
        if fin:
            ch = float(w.fin[j])
            f = Hyp(h.b + o.lam * x + ch, text, h.lang + x, h.keys + ch, row, path, cols, ws=None if h.ws is None else h.ws + (text[at:].lstrip(' \n'),))
            pool = self.pools.setdefault(end, [])
            for i, p in enumerate(pool):
                if p.text == text:
                    if p.b < f.b:
                        pool[i] = f
                    break
            else:
                pool.append(f)
            pool.sort(key=lambda z: -z.b)
            del pool[o.beam:]
        if ub > -1e+20:
            self.active.append(Hyp(h.b + o.lam * xo, text, h.lang + xo, h.keys, row, path, cols, w, j, end, ub, at, h.ws))

class Search:

    def __init__(self, tok, V, lam=1.0, beam=4, inner=16, rho=0.8, delta=8.0, same=1, slip=SLIP, side=8, settle=6, joined=True, few=4, retry=16.0, cut=INF, apart=False, close=0):
        self.tok = tok
        self.lam, self.beam, self.inner, self.rho, self.delta, self.same, self.slip, self.side, self.every = (lam, beam, inner, rho, delta, same, slip, side, settle)
        self.close = close
        self.cut = cut
        self.apart = apart
        self.T = self.voc = Tokens(tok, V)
        self.joined, self.few, self.retry = (joined, few, retry)
        self.EOT = tok.token_to_id('<|endoftext|>')
        self.steps = self.nrows = 0
        self._w, self._set = ({}, None)
        self.words = None
        self.hk = None

    def _trees(self):
        key = (self.rho, tuple(sorted(self.slip.items())), None if TAB is None else TAB.version)
        if key != self._set or len(self._w) > 8000:
            self._w, self._set = ({}, key)
        return self._w

    def word(self, a, b=None, rare=False, pre=None, tau=None):
        hk = getattr(self, 'hk', None)
        if hk is not None and hk.owns(a, b):
            return hk.word(self, a, b, rare, pre, tau)
        a, b, W = (bytes(a), None if b is None else bytes(b), self._trees())
        if _ctxd():
            k = (a, b, rare, pre, None if tau is None else tuple(tau))
        else:
            k, pre, tau = ((a, b, rare), None, None)
        if k not in W:
            if rare == 'exact':
                rd = readings(a, self.slip, exact=True, pre=pre, tau=tau)[:1]
            elif rare:
                rd = rare_readings(a, self.slip, pre, tau)
            elif b is not None:
                rd = joined_readings(a, b, self.slip, tau)
            else:
                rd = readings(a, self.slip, pre=pre, tau=tau) + (split_readings(a, self.slip, tau) if self.joined else [])
            if TAKES and b is None and (rare != 'exact'):
                rd = [z for z, k in zip(rd, taker(a).many([c for c, _ in rd])) if k]
            W[k] = Word(rd, self) if rd else None
        return W[k]

    def rare(self, a, pre=None, tau=None):
        hk = getattr(self, 'hk', None)
        if hk is not None and hk.owns(a):
            yield from hk.rare(self, a, pre, tau)
            return
        a = bytes(a)
        if _ctxd():
            k = (a, None, True, pre, None if tau is None else tuple(tau))
        else:
            k, pre, tau = ((a, None, True), None, None)
        if TAB is not None and k not in self._trees():
            rd = (yield from (TAB.rare_parts(a, self.slip, pre, tau) if _ctxd() else TAB.rare_parts(a, self.slip)))
            if TAKES:
                yield
                rd = [z for z, k in zip(rd, taker(a).many([c for c, _ in rd])) if k]
            self._trees()[k] = Word(rd, self) if rd else None

    def counted(self, q, fin, known, part=1.0):
        out = []
        for v, i, t, x, j, *_ in fin:
            tx = q[i][0].text + self.T.S[t]
            c_ = self.words.cost(tx[max(tx.rfind(' '), tx.rfind('\n')) + 1:], known, part)
            out.append((v - c_, i, t, x - c_ / self.lam, j, x))
        return sorted(out, key=lambda z: -z[0])

    def front(self, ctx):
        b = ''.join((x + '\n' for x in ctx.split('\n') if x.strip()))
        return [self.EOT] + (self.tok.encode(b, add_special_tokens=False).ids if b else [])

    def settle(self, cache, live):
        moves = []
        for L in live:
            hs = L.hyps()
            if not hs:
                continue
            a, n = (hs[0].path, 0)
            m = min((len(h.path) for h in hs))
            while n < m and all((h.path[n] == a[n] for h in hs)):
                n += 1
            n = min(n, len(a) - 0)
            if n:
                moves.append((cache.line[hs[0].row], hs[0].row, hs[0].cols[:n]))
                for h in hs:
                    h.path, h.cols = (h.path[n:], h.cols[n:])
        used = sorted({c for L in live for h in L.hyps() for c in h.cols})
        if moves or len(used) < cache.mask.shape[1]:
            cache.settle(moves, used)
            to = {c: i for i, c in enumerate(used)}
            for L in live:
                for h in L.hyps():
                    h.cols = tuple((to[c] for c in h.cols))
