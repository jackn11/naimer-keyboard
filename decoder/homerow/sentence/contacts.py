# The names of your contacts, as the app hands them over, in memory only: names whose keys match a word you typed stand in
# front of the line, as text the model reads. hosts.py reads sites with the same code.
import copy
import hashlib
import heapq
import math
import re
import time
import unicodedata
import mlx.core as mx
from homerow.sentence import rows as R, search as SD
from homerow.sentence.live import State, _copy, words_of_keys
from homerow.sentence.model import YIELD_LAYERS, Cache, _rot, log_softmax
MOST = 5
LEAST = 4
AHEAD = 3
FIRST = 100
WHO = 2
RARE = 12.0
CHUNK = 64
HEAD, JOIN, TAIL = ('People: ', ', ', '\n')
FORM = 'list'
LEADS = {'chat': 'Chat with ', 'line': 'talked to '}
APP = 'app'
TOLD_MOST = 20000
TOLD_CHARS = 80
TOLD_STEP = 256

def norm(codes):
    return bytes(codes).translate(SD.UNKNOWN).translate(SD.COLS)

def keys_of(word):
    c = SD.code_of(word.lower())
    return None if c is None else c.translate(SD.COLS)
TAILS = sorted({keys_of(x) for x in (',', '.', '!', '?', ';', ':', "'", "'s", "'s,", "'s.", "'s!", "'s?")}, key=len, reverse=True)

def cut(k):
    return [k[:-len(t)] for t in TAILS if len(k) > len(t) and k.endswith(t)]

def setting(value):
    files, *more = value.split(';')
    opt = dict(most=MOST, least=LEAST, ahead=AHEAD, rare=RARE, first=FIRST, who=WHO)
    for x in more:
        k, _, v = x.strip().partition('=')
        if k == 'form' and (v.strip() == 'list' or v.strip() in LEADS):
            opt[k] = v.strip()
        elif k in opt:
            opt[k] = float(v) if k == 'rare' else int(v)
    return ([p for p in files.split(':') if p.strip()], opt)

class Table:

    def __init__(self, named, most=MOST, least=LEAST):
        self.whole, self.more, self.size, self.most, self.least = ({}, {}, 0, most, least)
        for name, _ in named:
            self.add(name)

    def add(self, name):
        for w in name.split():
            k = keys_of(w) if len(w) >= self.least and w[0].isalpha() else None
            if k is None:
                continue
            self.size += 1
            x = self.whole.get(k, ())
            if len(x) < self.most and name not in x:
                self.whole[k] = x + (name,)
            for n in range(2, len(k)):
                x = self.more.get(k[:n], ())
                if x is not None and name not in x:
                    self.more[k[:n]] = x + (name,) if len(x) < self.most else None

def more(c, ids, stop=None):
    w, f = (c.w, c.fixed)
    F0, P, n = (f.P, c.plen[0], len(ids))
    g, h, hd = (w.nkv, w.nh // w.nkv, w.hd)
    pk, pv = (list(c.pk), list(c.pv))
    x = w.embed(mx.array(ids))
    cos, sin = w.cos_sin(mx.arange(F0 + P, F0 + P + n))
    cos, sin = (cos.astype(w.dt)[None], sin.astype(w.dt)[None])
    allow = mx.arange(P + n)[None] <= (P + mx.arange(n))[:, None]
    for i in range(w.L):
        if stop is not None and i and (i % YIELD_LAYERS == 0):
            if stop():
                return None
            mx.async_eval(x, *pk[i - YIELD_LAYERS:i], *pv[i - YIELD_LAYERS:i])
        p = f'model.layers.{i}.'
        y = w.norm(x, p + 'input_layernorm')
        q = w.lin(y, p + 'self_attn.q_proj', w.qb).reshape(n, w.nh, hd)
        k = w.lin(y, p + 'self_attn.k_proj', w.qb).reshape(n, g, hd)
        v = w.lin(y, p + 'self_attn.v_proj', w.qb).reshape(n, g, hd)
        if w.qk_norm:
            q, k = (w.norm(q, p + 'self_attn.q_norm'), w.norm(k, p + 'self_attn.k_norm'))
        q, k, v = (q.transpose(1, 0, 2), k.transpose(1, 0, 2), v.transpose(1, 0, 2))
        q, k = (_rot(q, cos, sin, hd), _rot(k, cos, sin, hd))
        K, V = (mx.concatenate([pk[i][0, :, :P], k], axis=1), mx.concatenate([pv[i][0, :, :P], v], axis=1))
        pk[i], pv[i] = (K[None], V[None])
        qg = (q * hd ** (-0.5)).reshape(g, h, n, hd)
        sf = (qg @ f.k[i].swapaxes(-1, -2)[:, None]).astype(mx.float32)
        so = mx.where(allow, (qg @ K.swapaxes(-1, -2)[:, None]).astype(mx.float32), -1e+30)
        pr = mx.softmax(mx.concatenate([sf, so], axis=-1), axis=-1).astype(w.dt)
        o = pr[..., :F0] @ f.v[i][:, None] + pr[..., F0:] @ V[:, None]
        x = x + w.lin(o.reshape(w.nh, n, hd).transpose(1, 0, 2).reshape(n, w.nh * hd), p + 'self_attn.o_proj')
        x = x + w.mlp(w.norm(x, p + 'post_attention_layernorm'), p)
    LP = log_softmax(w.head(w.norm(x[-1:], 'model.norm')))
    mx.eval(LP, pk, pv)
    c.pk, c.pv, c.plen, c.pos = (pk, pv, [P + n], [F0 + P + n])
    return LP

def named(live, S, ids, pre=None):
    if pre is not None:
        while pre[0].plen[0] < len(pre[1]):
            n = pre[0].plen[0]
            more(pre[0], pre[1][n:n + CHUNK], live.give_way())
            yield
        ids = list(pre[1]) + list(ids)
    seqs = [list(ids) + (list(live.tok.encode(h.text, add_special_tokens=False).ids) if h.text else []) for h in S.pool]
    c, m = (0, min(map(len, seqs)))
    while c < m and all((s[c] == seqs[0][c] for s in seqs)):
        c += 1
    cache, LP = (Cache.after(live.w, live.fr) if pre is None else pre[0].copy(), None)
    cache.names = tuple(ids)
    a = cache.plen[0]
    while a < c:
        x = more(cache, seqs[0][a:min(a + CHUNK, c)], live.give_way())
        if x is not None:
            LP, a = (x, min(a + CHUNK, c))
        yield
    rest = [tuple(s[c:]) for s in seqs]
    rows_, where, ends, d = ([()], {(): ((), ())}, set(rest), 0)
    while any((len(x) > d for x in rest)):
        need, at = (list(dict.fromkeys((x[:d + 1] for x in rest if len(x) > d))), {x: r for r, x in enumerate(rows_)})
        keep = [r for r, x in enumerate(rows_) if x in ends]
        lp = cache.step([at[x[:-1]] for x in need], [x[-1] for x in need], keep)
        LP = mx.concatenate([lp, LP[cache.carry]]) if keep else lp
        live._launch(LP)
        col = cache.mask.shape[1] - 1
        for r, x in enumerate(need):
            p, q = where[x[:-1]]
            where[x] = (p + (live.uid + r,), q + (col,))
        live.uid += len(need)
        rows_, d = (need + [rows_[k] for k in keep], d + 1)
        yield
    at = {x: r for r, x in enumerate(rows_)}
    own = [at[x] for x in rest]
    cache.rows(own)
    LP, pool = (LP[mx.array(own)], [_copy(h) for h in S.pool])
    was = [h.row for h in S.pool]
    for i, h in enumerate(pool):
        h.row, (h.path, h.cols) = (i, where[rest[i]])
    tails, voc = (None, None)
    if live.mem is not None:
        n = live.mem.order
        tails = [tuple((list(live.fr.ids[-n:]) + s)[-n:]) for s in seqs]
        LP = live._mix(LP, tails)
    if S.voc is not None:
        nodes, lr = ([S.voc[0][r] for r in was], S.voc[1][mx.array(was)])
        LP, mm = live.expect.mix(LP, nodes, lr)
        voc = (nodes, lr, mm)
    L = SD.Line([], 0, live)
    L.pools, L.active = ({0: pool}, [])
    live.settle(cache, [L])
    if cache.apart:
        cache.share(len(ids))
    mx.eval(LP, cache.nk or (), cache.nv or (), cache.pk, cache.pv, cache.k, cache.v, cache.mask, *(voc[1:] if voc is not None else ()))
    T = State(pool, cache, LP, tails, S.result, None, S.steps, S.rows, voc, S.closed)
    T.spaced = S.spaced
    return T

class Read:
    __slots__ = ('i', 'key', 'S0', 'fr', 'names', 'keys', 'gen', 'S1', 'after', 'words', 'had', 'kept')

    def __init__(self, i, key, S0, fr, names, keys, had):
        self.i, self.key, self.S0, self.fr, self.names, self.keys, self.had = (i, key, S0, fr, names, keys, had)
        self.gen, self.S1, self.after, self.words, self.kept = (None, None, [], [], ())

    def still(self, done):
        now, n = (done[self.i:], 0)
        while n < min(len(now), len(self.words)) and now[n] == self.words[n]:
            n += 1
        if n < len(self.words):
            del self.words[n:], self.after[n:]
            self.gen = None

class People:
    HEAD = HEAD
    ONLY = None
    SHARE = True

    def __init__(self, table, most=MOST, ahead=AHEAD, rare=RARE, first=(), form=FORM):
        self.T, self.most, self.near, self.rare, self.first, self.lead = (table, most, ahead, rare, tuple(first), LEADS.get(form))
        self.n = dict(contact_words=0, contact_lines=0)
        self.line()

    def line(self):
        self.have = ()
        self.stood = []
        self.lost = []
        self.J = self.on = None
        self.at = self.old = None
        self.pre = {}
        self.twin, self.side, self.stuck = (None, None, False)

    def left(self):
        return bool(self.stood or self.on is not None)

    def report(self):
        return dict(self.n)

    def ok(self, e):
        live = e.live
        return not (e.lt or live.address or getattr(live, 'hk', None) is not None or any((e.place is P for k, P in e.places.items() if k == 'launcher' or k.startswith('search@'))))

    def form(self, name, cur):
        t = cur[0]
        up = SD.STAND[t] and (t < SD.KNOWN or chr(t - SD.KNOWN + 32).isalpha())
        if not up:
            return name.lower()
        return name if name != name.lower() else ' '.join((x[:1].upper() + x[1:] for x in name.split()))

    def find(self, cur):
        k, T, got = (norm(cur), self.T, ())
        for n in range(self.near or len(k), len(k) + 1):
            whole, on = (T.whole.get(k[:n], ()), T.more.get(k[:n], ()))
            if got and all((x in got for x in whole)) and (whole or on is None or any((x in got for x in on))):
                continue
            all_ = None if on is None or not self.near else tuple(dict.fromkeys(whole + on))
            got = all_ if all_ is not None and len(all_) <= self.most else whole
        form = lambda names: tuple(dict.fromkeys((self.form(x, cur) for x in names)))
        whole = T.whole.get(k, ())
        if not whole:
            shut = tuple(dict.fromkeys((x for c in self.cut(k) for x in T.whole.get(c, ()))))[:self.most]
            if shut:
                whole, got = (shut, tuple(dict.fromkeys(shut + tuple(got)))[:max(self.most, len(shut))])
        return (form(whole), form(got))

    def cut(self, k):
        return cut(k)

    def keys(self, codes):
        k = norm(codes)
        return {k} if k in self.T.whole else {k, *self.cut(k)}

    def fits(self, codes, keys):
        return not keys.isdisjoint(self.keys(codes))

    def stands(self, live, J):
        return live.fr is J.fr and (live.states.get(J.key) if J.key else live.root) is J.S0

    def leave(self, live, J, done):
        self.J = None
        if self.ONLY is None and J.i < len(done) and (J.S1 is not None) and (live.fr is J.fr) and (live._k(done[:J.i]) == J.key):
            self.lost.append(J)

    def put(self, live, J, S, after=(), stays=None):
        text = getattr(live, 'pinned', '')
        ok, got = (live.goes_on(text if stays is None else stays), [])
        for T in (S, *after):
            pool = [h for h in T.pool if ok(h.text)]
            if not pool:
                return False
            got.append((T, pool))
            ok = live.goes_on(text)
        for T, pool in got:
            T.pool = pool
        k, n = (J.key, len(J.key))
        for q in [q for q in live.states if len(q) > n and q[:n] == k]:
            del live.states[q]
        if n:
            live.states[k] = S
            live.states.move_to_end(k)
        else:
            live.root = S
        live.job = live._steps = live._next = live._disp = None
        return True

    def key(self, e, codes):
        live, self.at, self.old, ok = (e.live, None, None, self.ok(e))
        if not ok:
            self.J = None
            if not self.left() and (not self.lost):
                self.on = None
                return
        ws = words_of_keys(codes)
        done, (sep, cur) = ([w for w in ws[:-1] if w != ('', [])], ws[-1])
        n, N, J = (len(done), self.on, self.J)
        k, stays = (live._k(done), None)
        if self.ONLY is None and e.now is not None and (self.left() or self.lost or (J is not None and J.S1 is not None and (n > J.i))):
            stays = e._standing(e.now[1])
            if self.left() or not stays.startswith(live.pinned):
                live.pin(stays)
        if N is not None:
            self.on = None
            if (live.states.get(N.key) if N.key else live.root) is not N.S1:
                if self.ONLY is None and k[:N.i] == N.key:
                    self.lost.append(N)
            elif k[:N.i] != N.key and n == N.i and cur and self.fits(cur, N.keys):
                self.put(live, N, N.S0)
                self.lost = [N]
            elif n > N.i and self.fits(done[N.i][1], N.keys):
                self.stay(N, done[N.i][1])
            elif n == N.i and cur and self.fits(cur, N.keys):
                self.on = N
            else:
                self.put(live, N, N.S0)
        if J is not None and self.on is None:
            J.still(done)
            if not self.stands(live, J):
                self.leave(live, J, done)
            elif k[:J.i] != J.key:
                self.J = None
                if n > J.i and J.S1 is not None:
                    self.lost.append(J)
            elif n < J.i or (n > J.i and (not self.fits(done[J.i][1], J.keys))):
                self.J = None
            elif n > J.i and len(J.after) == n - J.i:
                self.J = None
                self.join(live, J, done, stays)
        self.gone(live, done, cur)
        if self.lost:
            self.back(live, done, cur, stays)
        if ok:
            self.at = (list(codes), done, sep, cur)

    def again(self, e, codes):
        *ws, cur = words_of_keys(codes)
        ws = [w for _, w in (*(w for w in ws if w != ('', [])), cur)]
        here = [J for J in (*self.stood, *self.lost, self.on) if J is not None]
        if self.ONLY is not None or (here and (not any((J.i < len(ws) and ws[J.i] and self.fits(ws[J.i], J.keys) for J in here)))):
            return
        now, e.now = (e.now, None)
        try:
            self.key(e, codes)
        finally:
            e.now = now

    def join(self, live, J, done, stays=None):
        if not self.put(live, J, J.S1, J.after, stays):
            return False
        k = live._k(done)
        for m, S in enumerate(J.after):
            live._keep(k[:J.i + 1 + m], S)
        self.count(J)
        self.stay(J, done[J.i][1])
        return True

    def gone(self, live, done, cur=()):
        k, back = (live._k(done), False)
        while self.stood:
            J = self.stood[-1]
            same = k[:len(J.key)] == J.key
            if same and len(done) > J.i and self.fits(done[J.i][1], J.keys):
                if self.ONLY is not None or self.on is not None or self.holds(live, J, k):
                    break
                same = False
            self.stood.pop()
            if not same:
                self.lost.insert(0, J)
            if (live.states.get(J.key) if J.key else live.root) is J.S1:
                back = self.put(live, J, J.S0) or back
        if back:
            self.J = self.on = None
        self.have = self.stood[-1].kept if self.stood else ()
        self.lost = [J for J in self.lost if self.fits(done[J.i][1] if J.i < len(done) else cur if J.i == len(done) else (), J.keys)]

    def holds(self, live, J, k):
        for n in range(len(k), len(J.key), -1):
            S = live.states.get(k[:n])
            if S is not None:
                a, b = (S.cache.names, J.S1.cache.names)
                if a is b or not a:
                    return a is b
                m = len(live.tok.encode(getattr(live.fr, 'who', ''), add_special_tokens=False).ids)
                return a[:len(b) - m] == b[:len(b) - m]
        return (live.states.get(J.key) if J.key else live.root) is J.S1

    def back(self, live, done, cur, stays=None):
        until, yields = (None if live.limit is None else time.monotonic() + live.limit, live.yields)
        live.yields = False
        try:
            while self.lost:
                J, over = (self.lost[0], self.lost[0].i < len(done))
                w, S0 = (done[J.i][1] if over else cur, live.state(done[:J.i], until))
                if live.short:
                    return
                del self.lost[0]
                if not S0.pool or S0.own is not None:
                    continue
                names = self.have + tuple((x for x in J.names[J.had:] if x not in self.have))
                N = Read(J.i, live._k(done[:J.i]), S0, live.fr, names, J.keys, len(self.have))
                N.gen = named(live, S0, *self.text(live, names, w, S0))
                while self.step(live, N, done):
                    pass
                if self.put(live, N, N.S1, (), stays):
                    if over:
                        self.stay(N, w)
                    else:
                        self.on = N
        finally:
            live.yields = yields

    def open(self, live, done, cur):
        if cur is not None and live._seen is not None:
            mass, going = live._seen
            return max((m - going.get(w, 0.0) for w, m in mass.items()), default=0.0) < math.exp(-self.rare)
        ws = done if cur is None else done + [(self.at[2], cur)]
        S, S0 = (live.states.get(live._k(ws)), live.states.get(live._k(ws[:-1])) if len(ws) > 1 else live.root)
        return bool(S is not None and S0 is not None and S.pool and S0.pool) and S.pool[0].b - S0.pool[0].b < -self.rare

    def odd(self, live):
        return live._seen is None or max(live._seen[0].values(), default=0.0) < math.exp(-self.rare / 2)

    def seen(self, e, codes):
        if self.at is None or self.at[0] != list(codes):
            return False
        codes, done, sep, cur = self.at
        J, live = (self.J, e.live)
        if self.on is not None or J is None or J.S1 is None or (J.i != len(done)) or (not cur) or (not self.fits(cur, J.keys)) or (not self.stands(live, J)) or (not self.open(live, done, cur)):
            return False
        self.J = None
        if not self.put(live, J, J.S1):
            J.S0.no = {**(J.S0.no or {}), J.names: getattr(live, 'pinned', '')}
            return False
        self.on = J
        self.count(J)
        return True

    def stay(self, J, w):
        ks = self.keys(w)
        self.have = J.kept = J.names[:J.had] + tuple((x for x in J.names[J.had:] if any((keys_of(y) in ks for y in x.split()))))
        if J not in self.stood:
            self.stood.append(J)

    def count(self, J):
        self.n['contact_words'] += 1
        self.n['contact_lines'] += not self.have

    def plan(self, live, done, cur):
        for i, w, over in ((len(done) - 1, done[-1][1] if done else None, True), (len(done), cur, False)):
            if not w or (self.ONLY is not None and i != self.ONLY):
                continue
            whole, near = self.find(w)
            new = [x for x in near if x not in self.have] if whole or not over else []
            if not new or (whole and (all((x in self.have for x in whole)) or not self.open(live, done, None if over else w))):
                continue
            if not whole and (not self.odd(live)):
                continue
            J = self.J
            if J is not None and J.i == i and (J.names == self.have + tuple(new)):
                return J
            key = live._k(done[:i])
            S0 = live.states.get(key) if key else live._root()
            if S0 is None or not S0.pool or S0.own is not None:
                continue
            names = self.have + tuple(new)
            if S0.no and names in S0.no and getattr(live, 'pinned', '').startswith(S0.no[names]):
                continue
            J = Read(i, key, S0, live.fr, names, {k for x in new for y in x.split() for k in [keys_of(y)] if k}, len(self.have))
            J.gen = named(live, S0, *self.text(live, names, w, S0))
            return J
        return None

    def standing(self, live, S0):
        c = getattr(S0, 'cache', None)
        names = tuple(getattr(c, 'names', ()) or ())
        if not names:
            return ()
        who = tuple(live.tok.encode(getattr(live.fr, 'who', ''), add_special_tokens=False).ids)
        if who and names[-len(who):] == who:
            names = names[:-len(who)]
        before = tuple(getattr(c, 'lines', ()) or ())
        n = sum((len(p) for _, p in before))
        if tuple((x for _, p in before for x in p)) != names[:n]:
            before, n = ((), 0)
        return tuple(((h, p) for h, p in before + ((getattr(c, 'head', None), names[n:]),) if h != self.HEAD and p))

    def text(self, live, names, w, S0=None):
        enc = lambda s: list(live.tok.encode(s, add_special_tokens=False).ids)
        end = enc(getattr(live.fr, 'who', ''))
        own = ('' if self.lead is None else self.lead) + JOIN.join(names) + TAIL
        other = self.standing(live, S0)
        up = self.form('a', w) == 'A' if self.first else None
        P = self.pre.get((other, up))
        if P is None or P[2] is not live.fr or P[3] != live.fr.P:
            C = Cache.after(live.w, live.fr)
            C.lines, C.head, C.apart = (other, self.HEAD, self.SHARE)
            start = [x for _, p in other for x in p]
            if self.first:
                start += enc(self.HEAD + JOIN.join(dict.fromkeys((self.form(x, w) for x in self.first))))
            P = (C, start, live.fr, live.fr.P)
            self.pre = {k: v for k, v in self.pre.items() if k[0] == other}
            self.pre[other, up] = P
        if not self.first:
            return (enc((self.HEAD if self.lead is None else '') + own) + end, P[:2])
        return (enc((JOIN if self.lead is None else TAIL) + own) + end, P[:2])

    def idle(self, e, first):
        if self.at is None or self.on is not None or self.lost:
            return False
        live = e.live
        codes, done, sep, cur = self.at
        J = self.J
        if J is not None and (not self.stands(live, J)):
            self.leave(live, J, done)
            if self.lost:
                return False
            J = None
        if J is None or not (J.i < len(done) and self.fits(done[J.i][1], J.keys)):
            J = self.J = self.plan(live, done, cur)
        if J is None:
            return False
        over = J.i < len(done)
        whole = over or (cur and self.fits(cur, J.keys))
        if first and (not whole):
            return False
        if J.gen is None and (not over or len(J.after) == len(done) - J.i):
            return False
        if not self.step(live, J, done) and whole and (not over):
            d = live._disp
            if self.seen(e, codes):
                live.keys(codes)
                self.old = d[2] if d is not None else None
        return True

    def step(self, live, J, done):
        if J.gen is None:
            J.words = done[J.i:J.i + len(J.after) + 1]
            J.gen = live._reading(J.after[-1] if J.after else J.S1, done, J.i + len(J.after))
        try:
            next(J.gen)
        except StopIteration as x:
            J.gen = None
            if J.S1 is None:
                J.S1 = x.value
            else:
                J.after.append(x.value)
            return False
        except Exception:
            self.J = None
            raise
        return True

    def carry(self, e, codes):
        live, O, P = (e.live, e.live.other, self.there(e.live))
        if O is None or self.on is not None or (not (self.stood or (P is not None and P.stood))):
            return False
        if P is None:
            P = copy.copy(self)
            P.n = dict(self.n)
            P.line()
            P.side, self.twin = (O, P)
        keep = (live._steps, live._next, live._disp, live._want, live._idling)
        O.swap(live)
        live._idling = True
        try:
            return P.follow(live, self.stood, [w for w in words_of_keys(codes)[:-1] if w != ('', [])])
        finally:
            O.swap(live)
            live._steps, live._next, live._disp, live._want, live._idling = keep

    def follow(self, live, stood, done):
        if self.stuck:
            return False
        self.gone(live, done)
        self.lost = []
        if self.J is not None:
            self.J.still(done)
        same = lambda a, b: (a.i, a.names) == (b.i, b.names)
        n = next((m for m, (a, b) in enumerate(zip(self.stood, stood)) if not same(a, b)), min(len(self.stood), len(stood)))
        while len(self.stood) > n:
            J = self.stood.pop()
            if (live.states.get(J.key) if J.key else live.root) is J.S1:
                self.put(live, J, J.S0)
            self.have = self.stood[-1].kept if self.stood else ()
        if n == len(stood):
            return False
        A, J = (stood[n], self.J)
        if J is None or not same(J, A) or (not self.stands(live, J)):
            key = live._k(done[:A.i])
            S0 = live.states.get(key) if key else live._root()
            if S0 is None or not S0.pool or S0.own is not None or (A.i >= len(done)) or (not self.fits(done[A.i][1], A.keys)):
                self.stuck = True
                return False
            J = self.J = Read(A.i, key, S0, live.fr, A.names, A.keys, A.had)
            J.gen = named(live, S0, *self.text(live, A.names, done[A.i][1], S0))
        if J.gen is None and len(J.after) == len(done) - J.i:
            self.J = None
            self.stuck = not self.join(live, J, done)
            return not self.stuck
        self.step(live, J, done)
        return True

    def there(self, live):
        return self.twin if self.twin is not None and self.twin.side is live.other else None

    def moves(self, live):
        what = lambda P: [(J.i, J.names) for J in P.stood] if P is not None else []
        return self.on is None and (not self.lost) and (what(self.there(live)) == what(self))

    def moved(self, e, codes):
        stood, pre = (self.twin.stood, self.twin.pre) if self.stood else ([], {})
        self.line()
        self.stood, self.pre = (stood, pre)
        self.key(e, codes)

    def paused(self, e, w):
        if self.at is None or w is None:
            return w
        codes, done, sep, cur = self.at
        J = self.J
        if J is not None and J.i == len(done) and (J.S1 is None) and cur and self.fits(cur, J.keys) and self.open(e.live, done, cur):
            return None
        if self.old is None or e.live._disp is None:
            return w
        x = w or e.live._disp[2]
        return '' if x == self.old else x
LETTERS = str.maketrans({'ß': 'ss', 'ẞ': 'SS', 'æ': 'ae', 'Æ': 'Ae', 'œ': 'oe', 'Œ': 'Oe', 'ø': 'o', 'Ø': 'O', 'ł': 'l', 'Ł': 'L', 'đ': 'd', 'Đ': 'D', 'ð': 'd', 'Ð': 'D', 'þ': 'th', 'Þ': 'Th', 'ı': 'i', 'ħ': 'h', 'Ħ': 'H', '’': "'", '‘': "'", 'ʼ': "'", '´': "'", '`': "'", '‐': '-', '‑': '-', '–': '-'})
WORD = re.compile("[A-Za-z][A-Za-z.'\\-]*")

def typeable(name):
    s = ''.join((c for c in unicodedata.normalize('NFKD', name[:4 * TOLD_CHARS].translate(LETTERS)) if not unicodedata.combining(c)))
    ws = [w for w in (x.strip(',;:"') for x in s.split()) if WORD.fullmatch(w)]
    if sum(map(len, ws)) > 3 and all((w.isupper() for w in ws)):
        ws = [w[0] + w[1:].lower() for w in ws]
    while sum(map(len, ws)) + len(ws) - 1 > TOLD_CHARS:
        ws.pop()
    return ' '.join(ws)

class Told:

    def __init__(self, opt):
        self.opt = opt
        self.got, self.at = ([], 0)
        self.making = self.new = None

    def take(self, names, part, more):
        if part != 0 and part != self.at:
            self.got, self.at = ([], 0)
            return False
        if part == 0:
            self.got = []
        self.got += names[:max(0, TOLD_MOST - len(self.got))]
        self.at = part + 1
        if not more:
            self.making, self.got, self.at = (self._make(self.got), [], 0)
        return True

    def holds(self):
        return bool(self.got) or self.making is not None or (self.new is not None and self.new[0] is not None)

    def drop(self):
        self.got, self.at, self.making, self.new = ([], 0, None, None)

    def order(self, names):
        return heapq.nsmallest(self.opt['first'], names, key=lambda x: hashlib.sha256(x.lower().encode()).digest())

    def _make(self, names):
        T, had = (Table((), self.opt['most'], self.opt['least']), {})
        for i, x in enumerate(names):
            x = typeable(x)
            if x and x.lower() not in had:
                had[x.lower()] = x
                T.add(x)
            if i % TOLD_STEP == TOLD_STEP - 1:
                yield
        if not T.size:
            return None
        return People(T, self.opt['most'], self.opt['ahead'], self.opt['rare'], self.order(had.values()), self.opt.get('form', FORM))

    def idle(self):
        if self.making is None:
            return False
        try:
            next(self.making)
        except StopIteration as x:
            self.making, self.new = (None, (x.value,))
        return True

    def next(self):
        new, self.new = (self.new, None)
        return new

def told(value):
    names, opt = setting(value)
    return Told(opt) if [x.strip().lower() for x in names] == [APP] else None
