# In a browser's address bar, common sites whose keys match the first word stand in front of the line, as text the model
# reads; nothing is mixed into the model's chances.
import bisect
import os
from homerow.sentence import contacts as CT
from homerow.sentence import sites as ST
MOST = 5
AHEAD = 3
FIRST = 100
OPEN = -100.0
AFTER = CT.keys_of('/')

def setting(value):
    value = value.strip()
    if value.lower() in ('', '0', 'off', 'none', 'false'):
        return None
    opt = dict(most=MOST, ahead=AHEAD, first=FIRST)
    for x in value.split(';'):
        k, _, v = x.strip().partition('=')
        if k in opt:
            opt[k] = int(v)
    return opt

def listed(path):
    col, out = ({}, {})
    with open(path, encoding='utf-8') as f:
        for line in f:
            x = line.rstrip('\n').split('\t')
            if x[0].startswith('#') or len(x) < 2:
                continue
            if 'typed' in x[1:]:
                col = {c: i for i, c in enumerate(x) if i}
                continue
            h = ST.bare(x[0])
            if h is None:
                continue
            c = out.setdefault(h, [0.0, 0.0])
            for j, name in enumerate(('typed', 'visits')):
                try:
                    c[j] += max(float(x[col.get(name, 2 if name == 'typed' else 1)]), 0.0)
                except (IndexError, ValueError):
                    pass
    return out

def told(sites):
    out = {}
    for host, c in sites.items() if isinstance(sites, dict) else ():
        h = ST.bare(host) if isinstance(host, str) else None
        if h is None or not isinstance(c, dict):
            continue
        o = out.setdefault(h, [0.0, 0.0])
        for j, name in enumerate(('typed', 'seen')):
            n = c.get(name)
            if isinstance(n, (int, float)) and (not isinstance(n, bool)) and (n > 0):
                o[j] += float(n)
    return out

def order(*lists):
    got = {}
    for d in lists:
        for h, (t, v) in d.items():
            g = got.setdefault(h, [0.0, 0.0])
            g[0] += t
            g[1] += v
    return [h for h, _ in sorted(got.items(), key=lambda q: (q[1][0] <= 0, -q[1][0], -q[1][1], q[0]))]

class Index:

    def __init__(self, hosts, most=MOST):
        rows = sorted(((k, i, h) for i, h in enumerate(hosts) for k in [CT.keys_of(h)] if k))
        self.keys, self.rows, self.most = ([r[0] for r in rows], [(r[1], r[2]) for r in rows], most)

    def whole(self, k):
        i, j = (bisect.bisect_left(self.keys, k), bisect.bisect_right(self.keys, k))
        return tuple((h for _, h in sorted(self.rows[i:j])[:self.most]))

    def more(self, k):
        if len(k) < 2:
            return ()
        i, j = (bisect.bisect_right(self.keys, k), bisect.bisect_left(self.keys, k + b'\xff'))
        if j - i > self.most:
            return None
        return tuple((h for _, h in sorted(self.rows[i:j])))

class _Whole:

    def __init__(self, own, pub, most):
        self.own, self.pub, self.most = (own, pub, most)

    def get(self, k, default=()):
        got = tuple(dict.fromkeys(self.own.whole(k) + self.pub.whole(k)))[:self.most]
        return got or default

    def __contains__(self, k):
        return bool(self.get(k))

class _More(_Whole):

    def get(self, k, default=()):
        mine = self.own.more(k)
        if mine is None or mine:
            return mine
        pub = self.pub.more(k)
        return None if pub is None else pub or default

class Table:

    def __init__(self, own, pub, most=MOST):
        self.whole, self.more = (_Whole(own, pub, most), _More(own, pub, most))
        self.size = len(own.keys) + len(pub.keys)

class Hosts(CT.People):
    HEAD = 'Sites: '
    ONLY = 0
    SHARE = False

    def __init__(self, before=None, public=(), most=MOST, ahead=AHEAD, first=FIRST):
        self.before, self.told, self.nfirst, self.public = (dict(before or {}), {}, first, list(public))
        self.pub = Index(self.public, most)
        CT.People.__init__(self, None, most, ahead, OPEN, (), 'list')
        self.n = dict(site_words=0, site_lines=0)
        self.make()

    def make(self):
        own = order(self.before, self.told)
        self.typed = sum((1 for h in own if self.before.get(h, [0])[0] + self.told.get(h, [0])[0] > 0))
        self.T = Table(Index(own, self.most), self.pub, self.most)
        mine = set(own)
        self.first = tuple((own + [h for h in self.public[:self.nfirst] if h not in mine])[:self.nfirst])
        self.pre = {}

    def take(self, sites):
        if sites is None:
            return
        t = told(sites)
        if t != self.told:
            self.told = t
            self.make()

    def ok(self, e):
        live = e.live
        return bool(getattr(live, 'address', False)) and (not (e.lt or getattr(live, 'hk', None) is not None))

    def form(self, name, cur):
        return name

    def cut(self, k):
        return [k[:i] for i in range(len(k) - 1, 0, -1) if k[i:i + 1] == AFTER]

    def left(self):
        return False

    def count(self, J):
        self.n['site_words'] += 1
        self.n['site_lines'] += not self.have

    def report(self):
        return dict(self.n, sites_typed=self.typed)

class Lists:

    def __init__(self, *lists):
        self.lists = [x for x in lists if x is not None]

    def line(self):
        for x in self.lists:
            x.line()

    def key(self, e, codes):
        for x in self.lists:
            x.key(e, codes)

    def again(self, e, codes):
        for x in self.lists:
            x.again(e, codes)

    def seen(self, e, codes):
        return any((x.seen(e, codes) for x in self.lists))

    def idle(self, e, first):
        return any((x.idle(e, first) for x in self.lists))

    def paused(self, e, w):
        for x in self.lists:
            w = x.paused(e, w)
        return w

    def left(self):
        return any((x.left() for x in self.lists))

    def carry(self, e, codes):
        up = [x for x in self.lists if x.stood or x.there(e.live) is not None]
        return len(up) == 1 and up[0].carry(e, codes)

    def moves(self, live):
        return all((x.moves(live) for x in self.lists))

    def moved(self, e, codes):
        for x in self.lists:
            x.moved(e, codes)

    def report(self):
        out = {}
        for x in self.lists:
            out.update(x.report())
        return out

def load(value, domains=()):
    opt = setting(value)
    if opt is None:
        return None
    before = {}
    for d in domains:
        for h, (t, v) in d.items():
            b = before.setdefault(h, [0.0, 0.0])
            b[0] += t
            b[1] += v
    return Hosts(before, ST.lines('sites.txt'), opt['most'], opt['ahead'], opt['first'])
