# What a word's keys may have been meant as, each reading with log P(keys typed | keys meant), from sliptab.json.
import math
KINDS = ('sub-near', 'sub-far', 'del', 'del-double', 'dbl', 'stray-near', 'stray-far', 'swap')
ONE = lambda kc, q: 1.0
PART = 16
SUBK = (tuple(('1%d' % a for a in range(32))), tuple(('0%d' % a for a in range(32))))
DELK = (tuple(('2%d' % a for a in range(32))), tuple(('3%d' % a for a in range(32))))

def ctx_at(sym, i):
    return sym[max(0, i - 3):i][::-1] + ('s' if i < 3 else '')

def misspelled(path):
    out = {}
    with open(path, encoding='utf-8') as f:
        for ln in f:
            if not ln.startswith('#'):
                m, _, q = ln.rstrip('\n').partition('\t')
                out[m] = [(w, float(r)) for w, _, r in (x.rpartition('=') for x in q.split())]
    return out

def contracted(pairs, path):
    out = dict(pairs)
    with open(path, encoding='utf-8') as f:
        for ln in f:
            if not ln.startswith('#'):
                m, w, r = ln.rstrip('\n').split('\t')
                out[m] = [(x, q) for x, q in out.get(m, ()) if x != w] + [(w, float(r))]
    return out

def dictionary(path):
    with open(path, encoding='utf-8') as f:
        return frozenset((ln.strip() for ln in f if ln.strip() and (not ln.startswith('#'))))

class Tab:

    def __init__(self, T, scale=1.0, far=True, KEY0=103, KNOWN=128, SP=8, maxslip=24):
        self.T, self.scale, self.far, self.KEY0, self.KNOWN, self.SP, self.maxslip = (T, float(scale), far, KEY0, KNOWN, SP, maxslip)
        self.table_id = '%s x%g far%d' % (T.get('version', '?'), self.scale, int(far))
        self._version = self.table_id
        self.person = None
        self.symtab = bytes((48 + (t - KEY0) // 2 if KEY0 <= t < KNOWN else 111 for t in range(256)))
        self.sub, self.dl, self.swap = (T['sub'], T['del'], T['swap'])
        self.nplaces = len(self.sub)
        self.tnear = [frozenset(x) for x in T['near']] if T.get('near') is not None else None
        self.isnear = (lambda a, b: abs(a - b) == 1) if self.tnear is None else lambda a, b: b in self.tnear[a]
        self.marks = (7, 8, 9)
        self._unseen()
        self.subpl, self.delpl = (T['sub_place'], T['del_place'])
        self.del_double, self.dbl, self.near, self.farr = (T['del_double'], T['dbl'], T['stray_near'], T['stray_far'])
        self.nospace, self.xspace, self.spswap, self.second = (T['nospace'], T['xspace'], T['spswap'], T['second'])
        self.subrow = [sum(r) for r in self.sub]
        self.subnear = [sum((x for b, x in enumerate(r) if self.isnear(a, b))) for a, r in enumerate(self.sub)]
        self.subfar = [sum((x for b, x in enumerate(r) if b != a and (not self.isnear(a, b)))) for a, r in enumerate(self.sub)]
        self.spell = {}
        self.spelt = {}
        self.space_scale = None

    def _unseen(self):
        P = self.nplaces
        seen = [a for a in range(P) if sum(self.sub[a]) > 0]
        if not seen or len(seen) == P:
            return
        mean = lambda xs: sum(xs) / len(xs) if xs else 0.0
        near = mean([self.sub[a][b] for a in seen for b in range(P) if b != a and self.isnear(a, b)])
        far = mean([self.sub[a][b] for a in seen for b in range(P) if b != a and (not self.isnear(a, b))])
        dl = mean([self.dl[a] for a in seen if self.dl[a] > 0])
        self.sub, self.dl = ([list(r) for r in self.sub], list(self.dl))
        for a in range(P):
            if a not in seen:
                self.sub[a] = [0.0 if b == a else near if self.isnear(a, b) else far for b in range(P)]
                if self.dl[a] <= 0:
                    self.dl[a] = dl

    @property
    def version(self):
        P = self.person
        return self._version if P is None else self._version + P.tag

    def known_columns(self, col):
        t = bytearray(self.symtab)
        for c, k in col.items():
            for x in {c, c.upper()}:
                if 32 <= ord(x) < 127 and 0 <= self.KNOWN + ord(x) - 32 < 256:
                    t[self.KNOWN + ord(x) - 32] = 48 + k
        self.symtab = bytes(t)

    def _on(self):
        P = self.person
        return P if P is not None and P.n > 1 else None

    def _kid(self, it):
        K0, KN = (self.KEY0, self.KNOWN)
        return [(t - K0) // 2 if K0 <= t < KN else -1 for t in it]

    @staticmethod
    def _place(i, n):
        return 'only' if n == 1 else 'first' if i == 0 else 'last' if i == n - 1 else 'mid'

    def _gap_keys(self, p, q):
        nb = {x for x in (p, q) if x is not None and x >= 0}
        if self.tnear is not None:
            near = {k for x in nb for k in self.tnear[x]} - nb
            return (near, set(range(self.nplaces)) - near - nb)
        near = {k for x in nb for k in (x - 1, x + 1) if 0 <= k <= 9} - nb
        return (near, set(range(10)) - near - nb)

    def mass(self, it):
        if self._on() is not None:
            return self._mass_p(it)
        kid = self._kid(it)
        n = len(it)
        m = 0.0
        for i, a in enumerate(kid):
            if a < 0:
                continue
            pl = self._place(i, n)
            m += self.subrow[a] * self.subpl[pl] + self.dbl
            dbl = i and kid[i - 1] == a or (i + 1 < n and kid[i + 1] == a)
            if n > 1 and (not dbl):
                m += self.dl[a] * self.delpl[pl]
            if i + 1 < n and kid[i + 1] >= 0:
                m += self.del_double if kid[i + 1] == a else self.swap[a][kid[i + 1]]
        m += (n + 1) * (self.near + self.farr)
        return min(0.9, m * self.scale)

    def _mass_p(self, it):
        f = self.person.factor
        kid = self._kid(it)
        n = len(it)
        m = 0.0
        sym = it.translate(self.symtab).decode('latin-1')
        cx = [ctx_at(sym, i) for i in range(n + 1)]
        for i, a in enumerate(kid):
            if a < 0:
                continue
            pl = self.subpl[self._place(i, n)]
            c = cx[i]
            ca = str(a)
            r = i
            while r and kid[r - 1] == a:
                r -= 1
            m += (self.subnear[a] * f('0' + ca, c) + self.subfar[a] * f('1' + ca, c)) * pl + self.dbl * f('4' + ca, cx[r])
            dbl = i and kid[i - 1] == a or (i + 1 < n and kid[i + 1] == a)
            if n > 1 and (not dbl):
                m += self.dl[a] * self.delpl[self._place(i, n)] * f('2' + ca, c)
            if i + 1 < n and kid[i + 1] >= 0:
                m += self.del_double * f('3' + ca, cx[r]) if kid[i + 1] == a else self.swap[a][kid[i + 1]] * f('7' + ca, c)
        m0 = self.person.M[0]
        for j in range(n + 1):
            p = kid[j - 1] if j else None
            q = kid[j] if j < n else None
            near, far = self._gap_keys(p if p is None or p >= 0 else None, q if q is None or q >= 0 else None)
            c = cx[j]
            m += self.near / len(near) * sum((f('5%d' % b, c) for b in near)) if near else self.near * m0
            m += self.farr / len(far) * sum((f('6%d' % b, c) for b in far)) if far else self.farr * m0
        return min(0.9, m * self.scale)

    def _one(self, it):
        if self._on() is not None:
            return self._one_p(it)
        K0 = self.KEY0
        n, s = (len(it), self.scale)
        kid = self._kid(it)
        out = {}

        def add(code, p):
            if p > 0:
                out[code] = out.get(code, 0.0) + p
        caps = any((k >= 0 and (t - K0) % 2 for t, k in zip(it, kid)))
        for i in range(n):
            b = kid[i]
            if b < 0:
                continue
            sh = (it[i] - K0) % 2
            pl = self.subpl[self._place(i, n)]
            for a in range(self.nplaces):
                if a != b and (self.far or self.isnear(a, b)):
                    add(it[:i] + bytes([K0 + 2 * a + sh]) + it[i + 1:], s * self.sub[a][b] * pl)
            if i + 1 < n and kid[i + 1] >= 0 and (kid[i + 1] != b):
                add(it[:i] + bytes([it[i + 1], it[i]]) + it[i + 2:], s * self.swap[kid[i + 1]][b])
            if n > 1:
                self._too_many(it, kid, i, add, ONE)
        self._missed(it, kid, add, caps, ONE)
        for m in range(min(4, n) if self.spell else 0):
            if m and kid[n - m] not in self.marks:
                break
            for code, r in self.spell.get(bytes((k if k >= 0 else 255 for k in kid[:n - m])), ()):
                c = bytearray(code)
                if kid[0] >= 0 and K0 <= c[0] < self.KNOWN:
                    c[0] += (it[0] - K0) % 2
                add(bytes(c) + it[n - m:], r)
        out.pop(it, None)
        return out

    def _too_many(self, it, kid, i, add, fac):
        n, s, b = (len(it), self.scale, kid[i])
        if i and it[i - 1] == it[i]:
            return
        if i + 1 < n and it[i + 1] == it[i]:
            m = 1
            while i + m < n and it[i + m] == it[i]:
                m += 1
            r = i
            while r and kid[r - 1] == b:
                r -= 1
            add(it[:i] + it[i + 1:], s * self.dbl * (m - 1) * fac('4%d' % b, r))
        elif not (i and kid[i - 1] == b or (i + 1 < n and kid[i + 1] == b)):
            p = kid[i - 1] if i else None
            q = kid[i + 1] if i + 1 < n else None
            near, far = self._gap_keys(p, q)
            if b in near:
                add(it[:i] + it[i + 1:], s * self.near / len(near) * fac('5%d' % b, i))
            elif b in far:
                add(it[:i] + it[i + 1:], s * self.farr / len(far) * fac('6%d' % b, i))

    def _missed(self, it, kid, add, caps, fac):
        K0, n, s = (self.KEY0, len(it), self.scale)
        for j in range(n + 1):
            dp = self.delpl['first' if j == 0 else 'last' if j == n else 'mid']
            for k in range(self.nplaces):
                r = j
                while r and kid[r - 1] == k:
                    r -= 1
                for sh in (0, 1) if caps or j == 0 else (0,):
                    c = K0 + 2 * k + sh
                    if j and it[j - 1] == c:
                        continue
                    e = j
                    while e < n and it[e] == c:
                        e += 1
                    p = 0.0
                    for q in range(j, e + 1):
                        if q < n and kid[q] == k:
                            p += self.del_double * fac(DELK[1][k], r)
                        elif q == j and (not (j and kid[j - 1] == k)):
                            p += self.dl[k] * dp * fac(DELK[0][k], j)
                    add(it[:j] + bytes([c]) + it[j:], s * p)

    def _one_p(self, it):
        P = self.person
        f, memo = (P.factor, P.memo)
        K0 = self.KEY0
        n, s = (len(it), self.scale)
        kid = self._kid(it)
        sym = it.translate(self.symtab).decode('latin-1')
        cx = [ctx_at(sym, i) for i in range(n + 1)]
        out = {}

        def add(code, p):
            if p > 0:
                out[code] = out.get(code, 0.0) + p

        def fac(kc, q):
            v = memo.get(kc + cx[q])
            return v if v is not None else f(kc, cx[q])
        caps = any((k >= 0 and (t - K0) % 2 for t, k in zip(it, kid)))
        for i in range(n):
            b = kid[i]
            if b < 0:
                continue
            sh = (it[i] - K0) % 2
            c = cx[i]
            pl = self.subpl[self._place(i, n)]
            for a in range(self.nplaces):
                if a != b and (self.far or self.isnear(a, b)):
                    kc = SUBK[self.isnear(a, b)][a]
                    v = memo.get(kc + c)
                    add(it[:i] + bytes([K0 + 2 * a + sh]) + it[i + 1:], s * self.sub[a][b] * pl * (v if v is not None else f(kc, c)))
            if i + 1 < n and kid[i + 1] >= 0 and (kid[i + 1] != b):
                add(it[:i] + bytes([it[i + 1], it[i]]) + it[i + 2:], s * self.swap[kid[i + 1]][b] * f('7%d' % kid[i + 1], c))
            if n > 1:
                self._too_many(it, kid, i, add, fac)
        self._missed(it, kid, add, caps, fac)
        for m in range(min(4, n) if self.spell else 0):
            if m and kid[n - m] not in self.marks:
                break
            for code, r in self.spell.get(bytes((k if k >= 0 else 255 for k in kid[:n - m])), ()):
                c = bytearray(code)
                if kid[0] >= 0 and K0 <= c[0] < self.KNOWN:
                    c[0] += (it[0] - K0) % 2
                add(bytes(c) + it[n - m:], r)
        out.pop(it, None)
        return out

    def spelling(self, pairs, col, apos=None):
        ap = self.KNOWN + 7 if apos is None else apos
        for m, q in pairs.items():
            if m and all((c in col for c in m)):
                for w, r in q:
                    if r > 0 and w and all((c in col or c == "'" for c in w)):
                        code = bytes((self.KEY0 + 2 * col[c] if c in col else ap for c in w))
                        self.spell.setdefault(bytes((col[c] for c in m)), []).append((code, r))
                        if code != bytes((self.KEY0 + 2 * col[c] for c in m)):
                            self.spelt[code] = self.spelt.get(code, 0.0) + r
        self._version += ' spell%d' % len(self.spell)

    def spelt_share(self, it):
        if not self.spelt or not it:
            return 0.0
        K0, n = (self.KEY0, len(it))
        first = it[0] - (it[0] - K0) % 2 if K0 <= it[0] < self.KNOWN else it[0]
        out = 0.0
        for m in range(min(4, n)):
            if m and (not (K0 <= it[n - m] < self.KNOWN and (it[n - m] - K0) // 2 in self.marks)):
                break
            if n - m:
                out += self.spelt.get(bytes([first]) + it[1:n - m], 0.0)
        return out

    def readings(self, it, slip=None, maxslip=None, exact=False):
        it = bytes(it)
        n = len(it)
        off = self.scale <= 0 or (slip is not None and slip.get('rate', 1) <= 0)
        if off or not 0 < n <= (maxslip or self.maxslip) or (not any((k >= 0 for k in self._kid(it)))):
            return [(it, 0.0)]
        e = math.log1p(-min(0.9, self.mass(it) + self.spelt_share(it)))
        if exact:
            return [(it, e)]
        return [(it, e)] + [(c, math.log(p)) for c, p in self._one(it).items()]

    def split_readings(self, it, slip=None):
        it = bytes(it)
        n = len(it)
        if n < 2 or n > 24 or self.scale <= 0 or (slip is not None and slip.get('rate', 1) <= 0):
            return []
        c = math.log(self._sps() * self.nospace * self._m0())
        return [(it[:i] + bytes([self.SP]) + it[i:], c) for i in range(1, n)]

    def _sps(self):
        return self.scale if self.space_scale is None else self.space_scale

    def joined_readings(self, a, b, slip=None):
        a, b = (bytes(a), bytes(b))
        if self.scale <= 0 or (slip is not None and slip.get('rate', 1) <= 0) or (not a) or (not b) or (len(a) + len(b) > 24):
            return []
        m0 = self._m0()
        out = [(a + b, math.log(self._sps() * self.xspace * m0))]
        c, sp = (math.log(self._sps() * self.spswap / 2 * m0), bytes([self.SP]))
        if b[0] >= self.KEY0:
            out.append((a + b[:1] + (sp + b[1:] if len(b) > 1 else b''), c))
        if a[-1] >= self.KEY0 and len(a) > 1:
            out.append((a[:-1] + sp + a[-1:] + b, c))
        return out

    def _m0(self):
        P = self._on()
        return 1.0 if P is None else P.M[0]

    def rare_readings(self, it, slip=None):
        g = self.rare_parts(it, slip)
        while True:
            try:
                next(g)
            except StopIteration as e:
                return e.value

    def rare_parts(self, it, slip=None):
        it = bytes(it)
        n = len(it)
        if self.scale <= 0 or (slip is not None and slip.get('rate', 1) <= 0) or (not 3 <= n <= 14):
            return []
        one = self._one(it)
        best = {}
        l2 = math.log(self.second)
        for k, (code, p) in enumerate(one.items(), 1):
            if k % PART == 0:
                yield
            if len(code) > n and n < 5:
                continue
            two = self._one(code)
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
        for code in one:
            best.pop(code, None)
        return list(best.items())

    def events(self, it):
        K0 = self.KEY0
        n = len(it)
        kid = self._kid(it)
        ev = []
        for i in range(n):
            a = kid[i]
            if a < 0:
                continue
            sh = (it[i] - K0) % 2
            pl = self._place(i, n)
            for b in range(self.nplaces):
                if b != a:
                    ev.append((it[:i] + bytes([K0 + 2 * b + sh]) + it[i + 1:], self.sub[a][b] * self.subpl[pl], 'sub-near' if self.isnear(a, b) else 'sub-far'))
            ev.append((it[:i + 1] + it[i:i + 1] + it[i + 1:], self.dbl, 'dbl'))
            dbl = i and kid[i - 1] == a or (i + 1 < n and kid[i + 1] == a)
            if n > 1 and (not dbl):
                ev.append((it[:i] + it[i + 1:], self.dl[a] * self.delpl[pl], 'del'))
            if i + 1 < n and kid[i + 1] >= 0:
                if kid[i + 1] == a:
                    ev.append((it[:i] + it[i + 1:], self.del_double, 'del-double'))
                else:
                    ev.append((it[:i] + bytes([it[i + 1], it[i]]) + it[i + 2:], self.swap[a][kid[i + 1]], 'swap'))
        for j in range(n + 1):
            p = kid[j - 1] if j else None
            q = kid[j] if j < n else None
            if (p is not None and p < 0) and (q is not None and q < 0):
                continue
            near, far = self._gap_keys(p if p is None or p >= 0 else None, q if q is None or q >= 0 else None)
            for k in near:
                ev.append((it[:j] + bytes([K0 + 2 * k]) + it[j:], self.near / len(near), 'stray-near'))
            for k in far:
                ev.append((it[:j] + bytes([K0 + 2 * k]) + it[j:], self.farr / len(far), 'stray-far'))
        return ev

    def slip_word(self, it, rng, k=1.0):
        it = bytes(it)
        ev = self.events(it)
        tot = sum((p for _, p, _ in ev))
        if not ev or rng.random() >= min(0.95, tot * k):
            return None
        typed, _, kind = rng.choices(ev, [p for _, p, _ in ev])[0]
        kinds = [kind]
        if rng.random() < self.second:
            ev2 = self.events(typed)
            if ev2:
                typed, _, k2 = rng.choices(ev2, [p for _, p, _ in ev2])[0]
                kinds.append(k2)
        return (typed, kinds) if typed != it else None
