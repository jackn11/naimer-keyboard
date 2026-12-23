# The engine behind the sentence decoder: the model, the search and the text in front of a line, opened once.
import json
import math
import os
import re
import sys
import unicodedata
from homerow.keymap import KEY_OF
MEMORY = [0.0039, [1, 1, 1, 1], [0, 0.4, 0.2, 0], [42, 15, 12.4, 11]]
SESSION = 1500
LINES_BYTES = 1 << 20
REPLY_PIECES = 300
ANSWERS_MOST = 5
TALKS = 4
TALK_MOST = 40000
TALK_CHARS = 8
REPLY_CHUNK = 32
LEAD_CHUNK = 128
KINDS = 'search,email,chat'
REPLY_SLACK = 32
CHAT_PIECES = 64
ABOVE_CHARS = 4000
FILE_NAMES = 100
FILE_CHARS = 200
HEARD_STEP = 100
FENCE = re.compile('```.*?(```|$)', re.S)
PLAIN = str.maketrans({'‘': "'", '’': "'", '“': '"', '”': '"', '–': '-', '—': '-', '…': '...', '\xa0': ' ', '•': '-', '×': 'x', '→': '->', '−': '-', '\u2028': '\n', '\u2029': '\n', '\r': '\n', '￼': '', '\u200b': ''})

def chat_head(name, members=()):
    name = ' '.join((name or '').split())
    if not name:
        return ''
    others = []
    for m in members or ():
        m = ' '.join(m.split()) if isinstance(m, str) else ''
        if m and m != name and (m != 'Me') and (m not in others):
            others.append(m)
    return f'Chat with {name}' + (f' ({', '.join(others[:12])} and me)' if others else '')

def file_lines(files):
    if not isinstance(files, (list, tuple)):
        return ''
    out = []
    for x in files:
        if not isinstance(x, str):
            continue
        x = ' '.join(''.join((c if c.isprintable() else ' ' for c in x)).split())
        if x and len(x) <= FILE_CHARS:
            out.append(x)
    seen, keep = (set(), [])
    for x in reversed(out):
        if x not in seen:
            seen.add(x)
            keep.append(x)
    return '\n'.join(reversed(keep[:FILE_NAMES]))

def prose(text):
    lines = [re.sub('[ \\t]+', ' ', x).strip() for x in FENCE.sub('\n', text).translate(PLAIN).split('\n')]
    return '\n'.join((x for x in lines if x))
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

def _path(p):
    p = os.path.expanduser(p)
    return p if os.path.isabs(p) else os.path.join(ROOT, p)

def _files(name):
    return [_path(p) for p in os.environ.get(name, '').split(':') if p]
OFF = []

def _part(name, fn, *a, **k):
    try:
        return fn(*a, **k)
    except Exception as e:
        off(name, e)
        return None

def off(name, e):
    if name not in OFF:
        OFF.append(name)
        print('homerow: %s off (%s)' % (name, type(e).__name__), file=sys.stderr, flush=True)

def _model_file(folder, f):
    if not os.path.isfile(os.path.join(folder, f)):
        print('homerow: the sentence model has no %s: not ready' % f, file=sys.stderr, flush=True)
        raise FileNotFoundError("HOMEROW_SENT_MODEL: the sentence model's " + f)

def _text(p, errors='strict'):
    with open(p, encoding='utf-8', errors=errors) as f:
        return f.read()

def ended_lines(path, skip=(), most=LINES_BYTES):
    try:
        with open(path, 'rb') as f:
            size = f.seek(0, 2)
            f.seek(max(0, size - most))
            raw = f.read().decode('utf-8', 'replace')
    except OSError:
        return []
    out = []
    for ln in raw.splitlines()[1 if size > most else 0:]:
        try:
            r = json.loads(ln)
        except ValueError:
            continue
        if isinstance(r, dict) and r.get('ended') and isinstance(r.get('text'), str) and (r.get('kind') not in skip):
            out += [x.strip() for x in r['text'].split('\n') if x.strip()]
    return out

def front_text(enc, files, lines, n, name='front', right=None):
    texts = [t if right is None else right(t) for t in (_part(name, _text, p) for p in files) if t is not None]
    if right is not None:
        lines = [right(x) for x in lines]
    if not lines:
        whole = [t for x in texts for t in enc(x.rstrip('\n') + '\n')]
        if len(whole) <= n:
            return (whole, '')
    old = [x.strip() for t in texts for x in t.split('\n') if x.strip()]
    seq = [(x, False) for x in old] + [(x, True) for x in lines]
    seen, keep = (set(), [])
    for x, new in reversed(seq):
        if x not in seen:
            seen.add(x)
            keep.append((x, new))
    got, total = ([], 0)
    for x, new in keep:
        k = len(enc(x + '\n'))
        if k > n:
            continue
        if total + k > n:
            break
        got.append((x, new))
        total += k
    got.reverse()
    while got:
        ids = enc('\n'.join((x for x, _ in got)) + '\n')
        if len(ids) <= n:
            return (ids, '\n'.join((x for x, new in got if new)))
        del got[0]
    return ([], '')
BLOCK_RATIO = 20
BLOCK_LINES = 3
BLOCK_LINE_MOST = 200
WORD_EDGE = re.compile('^[^\\w@]+|[^\\w]+$')

def _his_words(line):
    return {w for w in (WORD_EDGE.sub('', x.lower()) for x in line.split()) if w and any((c.isalpha() for c in w))}

def vocab_block(texts, enc, n, public=None, right=None):
    import heapq
    import math
    if n <= 0:
        return []
    at = {}
    for t in texts:
        for x in t.split('\n'):
            x = x.strip()
            if x:
                at.pop(x, None)
                at[x] = len(at)
    lines = list(at)
    if not lines:
        return []
    ws = [_his_words(x) for x in lines]
    count, total = ({}, 0)
    for x, w in zip(lines, ws):
        total += len(x.split())
        for y in w:
            count[y] = count.get(y, 0) + 1
    public = public or {}
    weight = {}
    for y, c in count.items():
        if c < BLOCK_LINES:
            continue
        ratio = c / max(total, 1) / (max(public.get(y, 0.0), 1.0) / 242000000.0)
        if ratio >= BLOCK_RATIO:
            weight[y] = c * math.log(ratio)
    if not weight:
        return []
    size = {}
    heap = []
    for i, w in enumerate(ws):
        g = sum((weight.get(y, 0.0) for y in w))
        if g > 0:
            k = len(enc((lines[i] if right is None else right(lines[i])) + '\n'))
            if k <= BLOCK_LINE_MOST:
                size[i] = k
                heapq.heappush(heap, (-g / k, i))
    covered, chosen, used = (set(), [], 0)
    while heap and used < n:
        g, i = heapq.heappop(heap)
        now = sum((weight.get(y, 0.0) for y in ws[i] - covered)) / size[i]
        if now <= 0:
            continue
        if heap and now < -heap[0][0] - 1e-12:
            heapq.heappush(heap, (-now, i))
            continue
        if used + size[i] > n:
            continue
        chosen.append(i)
        covered |= ws[i] & weight.keys()
        used += size[i]
    if not chosen:
        return []
    text = ''.join(((lines[i] if right is None else right(lines[i])) + '\n' for i in sorted(chosen)))
    return enc(text)[:n]

def public_counts(path):
    out = {}
    try:
        with open(path, encoding='utf-8') as f:
            for ln in f:
                if ln[:1] != '#' and '\t' in ln:
                    w, c = ln.split('\t')[:2]
                    try:
                        out.setdefault(w.lower(), float(c))
                    except ValueError:
                        pass
    except OSError:
        return {}
    return out

def front_tokens():
    try:
        return max(0, int(os.environ.get('HOMEROW_SENT_FRONT_TOKENS', '').strip() or 0))
    except ValueError:
        return 0

def reply_answers():
    try:
        return min(max(1, int(os.environ.get('HOMEROW_SENT_REPLY_ANSWERS', '').strip() or 1)), ANSWERS_MOST)
    except ValueError:
        return 1

def own_front(enc, end, ntok, lines=(), right=None, opening=(), block=()):
    front = [end] + list(opening) + list(block)
    if not ntok:
        for t in (_part('front', _text, p) for p in _files('HOMEROW_SENT_FRONT')):
            if t is not None:
                front += enc((t if right is None else right(t)).rstrip('\n') + '\n')
        return (front, SESSION, '')
    cap = min(SESSION, ntok)
    ids, newer = front_text(enc, _files('HOMEROW_SENT_FRONT'), list(lines), max(0, ntok - cap - len(opening) - len(block)), right=right)
    return (front + ids, cap, newer)

def _spelled(texts, lines):
    from homerow.sentence import spelled as SP
    names = [ln.split('\t')[0] for t in (_part('names', _text, p, 'replace') for p in _files('HOMEROW_SENT_NAMES')) for ln in (t or '').split('\n')]
    sp = _part('spelling', SP.load, os.path.dirname(os.path.abspath(__file__)), [w for x in names for w in x.split()])
    if sp is not None:
        fronts = [t for t in (_part('front', _text, p) for p in _files('HOMEROW_SENT_FRONT')) if t is not None]
        sp.count('\n'.join(dict.fromkeys((x for t in texts + fronts + lines for x in t.split('\n')))))
    return sp

def newest(ids, room):
    n = k = 0
    while k < len(ids) and n + len(ids[-1 - k]) <= room:
        n += len(ids[-1 - k])
        k += 1
    return k

def after(words, last):
    n = len(last)
    for k in range(len(words), n - 1, -1):
        if words[k - n:k] == last:
            return k
    return 0

class Place:

    def __init__(self, base):
        self.base, self.session, self.F, self.lines = (list(base), [], None, 0)
        self.slens = []

class Engine:
    WARM = 'please send the notes from this morning to everyone on the team'
    lf = lb = lwant = None
    lt = ''
    given = None
    lines_given = 0
    talk = 0
    rtalk = False
    head = 1
    spelled = None
    people = None
    hosts = None
    emails = None
    told = None
    fill = False
    mine = 0
    block = ()

    def __init__(self, live, tok, front, memory, coding, reply=None, places=None):
        self.live, self.tok, self.mem = (live, tok, memory)
        self.SPACE, self.BREAK, self.key, known, self.char = coding
        self.known = lambda c: self._known(known(c))
        self.base = list(front)
        self.session = []
        self.slens = []
        self.cap = SESSION
        self.front = None
        self.asked = None
        self.reply = reply
        self.pf = getattr(live, 'fr', None)
        self.rf, self.rids, self.rver = (None, [], -1)
        self.side = self.using = False
        self.reply_lines = 0
        self.reply_live = False
        self.answers = 1
        self.talks = {}
        self.tids = {}
        self.reply_late = 0
        self._turn = False
        self.atext, self.aapp, self.aver, self.aseen = ('', None, 0, 0)
        self.aat = None
        self.abox = ('', '')
        self.ahead = ''
        self.af, self.aids, self.afor = (None, [], None)
        self.now = self.there = None
        self.places = {kind: Place(self.base if base is None else base) for kind, base in (places or {}).items()}
        self.place = self
        self.app, self.cur = (None, None)
        self.hver, self.hleft, self.hready, self.hused = (0, {}, {}, ())
        self.above_lines = self.above_late = self.above_set = self.above_box = 0
        self.files_on = os.environ.get('HOMEROW_SENT_FILES', '1').strip() != '0'
        self.lf, self.lb, self.lt, self.lwant = (None, None, '', None)

    def _known(self, t):
        hk = getattr(getattr(self, 'live', None), 'hk', None)
        return t if hk is None or t is None else hk.remap([t])[0]

    def ids(self, text):
        return self.tok.encode(text, add_special_tokens=False).ids

    def right(self, text):
        return text if self.spelled is None else self.spelled.right(text)

    def said(self, text):
        if self.spelled is not None:
            self.spelled.count(text)
        ids = self.ids(self.right(text) + '\n')
        at = self.place
        self.his(text, ids, (at.base + at.session)[-8:])
        if getattr(self.live, 'expect', None) is not None:
            self.live.expect.make()
        if getattr(self.live, 'address', False) and getattr(self.live, 'sites', None) is not None:
            from homerow.sentence.sites import address
            if address(text):
                return
        at.session, at.slens = _kept_lines(at.session + ids, list(getattr(at, 'slens', ())) + [len(ids)], self.cap)
        self.front = None

    def his(self, text, ids, before):
        if getattr(self.live, 'words', None) is not None:
            from homerow.sentence.words import words_in
            self.live.own |= words_in(text)
        if getattr(self.live, 'expect', None) is not None:
            self.live.expect.feed(self.right(text))
        if self.mem is not None:
            self.mem.add(before + ids, start=len(before))

    def corrected(self, text, corrected):
        pass

    def forget(self):
        self.session, self.slens, self.front = ([], [], None)
        for P in self.places.values():
            P.session, P.slens = ([], [])

    def start(self):
        self._unlead()
        if self.people is not None:
            self.people.line()
        s = self._second()
        if s is not None:
            F, r = s
            if F.ids != r or F.LP is None:
                F.set(r)
            if self.live.fr is not F or self.front != len(r):
                self.live.use_front(F)
            self.using, self.front, self.cur = (True, len(r), F)
            if F is self.rf:
                self.reply_lines += 1
            elif F is self.af:
                self.above_lines += 1
            else:
                self.place.lines += 1
            return
        if self.using:
            self.live.fr, self.using, self.front, self.cur = (self.pf, False, None, None)
        f = self.base + self.session
        if self.front != len(f) or not self.front:
            self.live.set_front(f)
            self.front = len(f)

    def late(self, keys, text, codes):
        self.now = None
        if self.front is None or not hasattr(self.live, 'beside') or self.lt:
            return
        self.now, self.near = ((keys, text, codes), getattr(self.live, 'near', None))
        F, P = (self._late(), self.people)
        if P is not None:
            P.key(self, keys + codes)
        if F is None or (P is not None and (not P.moves(self.live))):
            return
        k = self._keys_there(F)
        if self.near is not None:
            self.live.close_keys(k + codes, self.near)
        ok = self.live.move(F, k + codes, self.live.goes_on(self._standing(text)))
        if ok:
            keys[:] = k
            self.using, self.front, self.cur, self.now = (True, len(F.ids), F, None)
            if P is not None:
                P.moved(self, k + codes)
            if F is self.rf:
                self.reply_late += 1
            else:
                self.above_late += 1
        elif ok is None:
            self.there = None
        if not ok and self.near is not None:
            self.live.close_keys(keys + codes, self.near)

    def _late(self):
        if self.reply_live:
            F = self._late_reply()
            if F is not None:
                return F
        at = self.place
        if self.aids and self.aapp == self.app and (self.aver == self.aseen) and (at is self.aat) and (self.live.fr is not self.af) and (self.cur is None or self.cur is not self.rf) and (self.af.LP is not None) and (self.af.ids == at.base + self.aids + at.session):
            return self.af
        return None

    def _late_reply(self):
        F, R, at = (self.rf, self.reply, self.place)
        if F is None or not self.side or self.live.fr is F or (F.LP is None) or (at is not self._at(self.app)):
            return None
        if R.current()[0] != self.rver or not R.fresh():
            return None
        return F if F.ids == self._rall(at) else None

    def _rall(self, at):
        return at.base[:self.head] + self.rids if self.rtalk else at.base + self.rids + at.session

    def _keys_there(self, F=None):
        F = self.af if F is None else F
        keys, text, _ = self.now
        K = self.there
        if K is None or K[0] is not F or keys[:len(K[1])] != K[1]:
            K = self.there = (F, list(keys), self._chars(text))
        return K[2] + keys[len(K[1]):]

    def _chars(self, text):
        return [self.SPACE if c == ' ' else self.BREAK if c == '\n' else self.known(c) for c in self._standing(text)]

    def _standing(self, text):
        last = getattr(self, '_st', None)
        if last is not None and last[0] == text:
            return last[1]
        st = standing(text, self.known)
        self._st = (text, st)
        return st

    def _late_idle(self):
        F = self._late() if self.now is not None else None
        if F is None:
            return False
        codes = self._keys_there(F) + self.now[2]
        there = lambda: self.live.beside(F, codes) or (self.people is not None and self.people.carry(self, codes))
        if self.near is None:
            return there()
        taus, self.live.taus = (self.live.taus, self.live.gaps_at(codes, self.near))
        try:
            return there()
        finally:
            self.live.taus = taus

    def line(self, app, kind=None, sites=None):
        self.app = app
        new = self.told.next() if self.told is not None else None
        if new is not None or (self.people is not None and self.people.left()):
            self.front = None
        if new is not None:
            self.put_lists(new[0])
        if self.people is not None:
            self.people.line()
        self._hear(app)
        self.place = self._at(app, kind)
        own = getattr(self.live, 'sites', None)
        if own is not None:
            own.take(sites)
        if self.hosts is not None:
            self.hosts.take(sites)
        if hasattr(self.live, 'bar'):
            self.live.bar(kind == 'address')
        if self.reply is None and self.af is None and (self.place is self) and (not self.using):
            return
        self.side = False
        s = self._second()
        want, have = (s[0] if s is not None else None, self.cur if self.using else None)
        if want is not have or (want is not None and self.live.fr is not want):
            self.front = None

    def put_lists(self, names):
        self.named = names is not None
        lists = [x for x in (names, self.hosts, self.emails) if x is not None]
        if len(lists) > 1:
            from homerow.sentence import hosts as HS
            self.people = HS.Lists(*lists)
        else:
            self.people = lists[0] if lists else None

    def holds_names(self):
        return self.named or self.told.holds()

    def drop_names(self):
        self.told.drop()
        self.put_lists(None)
        if self.people is not None:
            self.people.line()
        live = self.live
        if getattr(live, 'back', None) is not None:
            live.back.reset()
        if getattr(live, 'fr', None) is not None and hasattr(live, 'use_front'):
            live.use_front(live.fr)
        clear = getattr(getattr(self.tok, 'model', None), '_clear_cache', None)
        if clear is not None:
            clear()
        self.front = None

    def _at(self, app, kind=None):
        if not self.places:
            return self
        from homerow.kinds import source_of
        of = source_of(kind, app)
        return self if of == 'search' and kind is None else self.places.get(of, self)

    def _own(self, at):
        if at is self:
            return self.pf
        if at.F is None and self.pf is not None:
            at.F = self.pf.fork(_common(self.pf.ids, at.base))
        return at.F

    def _hear(self, app):
        X = getattr(self.live, 'expect', None)
        if X is None or not getattr(self.reply, 'heard', ''):
            return
        want = ()
        if len(want) != len(self.hused) or any((a is not b for a, b in zip(want, self.hused))):
            X.heard(want)
            X.make()
            self.hused = want

    def _heard_idle(self):
        X, R = (getattr(self.live, 'expect', None), self.reply)
        if X is None or not getattr(R, 'heard', ''):
            return False
        v, conv, alls = R.lists()
        if v != self.hver:
            self.hver = v
            for k, ws in (('conv', conv), ('all', alls)):
                if self.hleft.get(k, (None,))[0] is not ws:
                    self.hleft[k] = [ws, 0, None]
        for k, q in self.hleft.items():
            ws, at, L = q
            if at < len(ws) or (L is None and k in self.hready and (not ws)):
                q[2] = X.place(ws[at:at + HEARD_STEP], L)
                q[1] = at + HEARD_STEP
                if q[1] >= len(ws):
                    self.hready[k], q[2] = (X.placed(q[2]), ())
                return True
        return False

    def ready(self):
        if self.front is None:
            self.start()
        self.live.ready()

    def note(self, app):
        if self.reply is not None:
            self.reply.note(app)

    def set_above(self, text, app, before='', after='', keep_box=False, kind=None, chat=None, members=None, files=None):
        names = file_lines(files) if kind == 'search' and self.files_on else ''
        if names:
            text, before, after, keep_box = (names, '', '', False)
        text = prose(text[-ABOVE_CHARS:]) if text else ''
        if keep_box:
            before, after = self.abox if app is not None and app == self.aapp else ('', '')
        else:
            before = prose(before[-ABOVE_CHARS:]) if before else ''
            after = prose(after[:ABOVE_CHARS]) if after else ''
        app = app if text or before or after else None
        at = None if app is None or kind in ('address', 'launcher') or (kind == 'search' and (not names)) else self._at(app, kind)
        head = ''
        if chat and at is not None:
            from homerow.kinds import source_of
            if source_of(kind, app) == 'chat':
                head = chat_head(prose(chat), [prose(m) for m in members or () if isinstance(m, str)])
        if (text, (before, after), app, at, head) != (self.atext, self.abox, self.aapp, self.aat, self.ahead):
            fresh = (before or after) and (before, after) != self.abox
            self.atext, self.abox, self.aapp, self.aat, self.ahead = (text, (before, after), app, at, head)
            self.aver += 1
            if text or before or after:
                self.above_set += 1
            if fresh:
                self.above_box += 1

    def _second(self):
        at, R = (self.place, self.reply)
        if self.side and at is self._at(self.app) and (R is not None) and (R.current()[0] == self.rver) and R.fresh():
            r = self._ready(self.rf, self.rids) if self.rids and (not self.rtalk) else None
            if self.rtalk and self.rf is not None:
                r = self._rall(at)
                r = r if len(r) - _common(self.rf.ids, r) <= REPLY_SLACK else None
            if r is not None:
                return (self.rf, r)
        if self.aapp is not None and self.aapp == self.app and (at is self.aat) and (self.aver == self.aseen):
            r = self._ready(self.af, self.aids) if self.aids else None
            if r is not None:
                return (self.af, r)
        if at is not self:
            r = self._ready(at.F, [])
            if r is not None:
                return (at.F, r)
        return None

    def _ready(self, F, more):
        at = self.place
        own = self.pf if at is self else at.F
        if F is None or own is None:
            return None
        r, f = (at.base + more + at.session, at.base + at.session)
        c = _common(F.ids, r)
        if c < len(at.base) + len(more) or len(r) - c > len(f) - _common(own.ids, f) + REPLY_SLACK:
            return None
        return r

    def _with(self, at):
        F = self._own(at)
        return F.fork(len(at.base)) if F is not None else None

    def reply_pieces(self, text, n=REPLY_PIECES):
        if not text or not text.strip() or n < 1:
            return []
        ids = self.ids(text)
        if len(ids) > n:
            text = self.tok.decode(ids[-n:]).split(' ', 1)[-1]
        text = ''.join((x + '\n' for x in text.split('\n') if x.strip()))
        return self.ids(text) if text else []

    def head_pieces(self, text, n):
        if not text or not text.strip() or n < 1:
            return []
        text = ''.join((x + '\n' for x in text.split('\n') if x.strip()))
        ids = self.ids(text)
        if len(ids) <= n:
            return ids
        cut = self.tok.decode(ids[:n])
        if not cut.endswith('\n'):
            i = max(cut.rfind(' '), cut.rfind('\n'))
            cut = cut[:i] if i > 0 else ''
        cut = ''.join((x + '\n' for x in cut.split('\n') if x.strip()))
        return self.ids(cut)[:n] if cut else []

    def above_pieces(self):
        h = self.ids(self.ahead + '\n') if self.ahead else []
        if len(h) > CHAT_PIECES:
            h = []
        before, after = self.abox
        if not before and (not after):
            if not h:
                return self.reply_pieces(self.atext)
            o = self.reply_pieces(self.atext, REPLY_PIECES - len(h))
            return h + o if o else []
        b = self.reply_pieces(before)
        left = REPLY_PIECES - len(h) - len(b)
        a = self.head_pieces(after, left) if left >= REPLY_CHUNK else []
        left -= len(a)
        o = self.reply_pieces(self.atext, left) if left >= REPLY_CHUNK else []
        return h + o + a + b

    def _reply_idle(self):
        if self._heard_idle():
            return True
        gw = getattr(self.live, 'give_way', None)
        stop = gw() if gw is not None else None
        if self.reply is not None and self._rf_idle(stop):
            return True
        if self.aver != self.aseen:
            self.aseen = self.aver
            ids = self.above_pieces() if self.aat is not None else []
            if ids != self.aids or self.aat is not self.afor:
                self.aids, self.afor = (ids, self.aat)
                self.af = self._with(self.aat) if ids else None
            return True
        if self.af is not None and self.live.fr is not self.af:
            at = self.afor
            if self.af.grow(at.base + self.aids + at.session, REPLY_CHUNK, stop) or self._late_idle():
                return True
        for P in self.places.values() if self.pf is not None else ():
            F = self._own(P)
            if self.live.fr is not F and F.grow(P.base + P.session, REPLY_CHUNK, stop):
                return True
        if self.using and self.pf is not None and (self.live.fr is not self.pf):
            return self.pf.grow(self.base + self.session, REPLY_CHUNK, stop)
        return False

    def _rf_idle(self, stop):
        return False

    def _rf_first(self):
        R = self.reply
        return R is not None and self.side and (self.front is not None) and (self.live.fr is not self.rf) and (self.rf is not None or R.current()[0] != self.rver)

    def read(self, keys, text, codes):
        if self.front is None:
            self.start()
        text = self._standing(text)
        self.live.pin(text)
        shown = self._led(text, self.live.keys(keys + codes))
        if self.people is not None and self.people.seen(self, keys + codes):
            shown = self._led(text, self.live.keys(keys + codes))
        if not shown.startswith(text):
            keys[:] = self._chars(text)
            if self.people is not None and (not getattr(self.live, 'joined', False)):
                if getattr(self.live, 'near', None) is not None:
                    self.live.close_keys(keys + codes, self.live.near)
                self.people.again(self, keys + codes)
            shown = self._led(text, self.live.keys(keys + codes))
        return shown[len(text):] if shown.startswith(text) else None

    def _led(self, text, shown):
        return ' ' + shown if self.lt and text[:1] == ' ' and (shown[:1] != ' ') else shown

    def leads(self):
        return getattr(self.live, 'fr', None) is not None and hasattr(self.live, 'use_front')

    def lead(self, text, now=True):
        live = self.live
        if not text:
            self.lwant = None
            if self.lt and self.front is not None and (live.fr is self.lf):
                seen = live.seen
                live.use_front(self.lb)
                live.seen = seen
            self.lt = ''
            return
        if self.front is None:
            self.start()
        on = self.lf is not None and live.fr is self.lf
        if on and text == self.lt:
            return
        base = self.lb if on else live.fr
        want = list(base.ids) + self.ids(standing(text, self.known))
        F = self.lf
        if F is None or self.lb is not base or _common(F.ids, want) < len(base.ids):
            F = base.fork(base.P)
        self.lf, self.lb, self.lwant = (F, base, want)
        if not now:
            return
        seen = live.seen
        if F.ids != want or F.LP is None:
            F.set(want)
        live.use_front(F)
        live.seen, self.lt, self.lwant = (seen, text, None)

    def _lead_idle(self):
        F, want = (self.lf, self.lwant)
        gw = getattr(self.live, 'give_way', None)
        if F is None or not F.grow(want, LEAD_CHUNK, gw() if gw is not None else None):
            self.lwant = None
            return False
        return True

    def _unlead(self):
        if self.lf is not None and self.live.fr is self.lf:
            self.live.fr = self.lb
        self.lt, self.lwant = ('', None)

    def others(self, keys, text, codes, j, n):
        allc = list(keys) + list(codes)
        seps = sum((c in (self.SPACE, self.BREAK) for c in keys))
        return self.live.others(allc, seps + j - (1 if allc[:1] in ([self.SPACE], [self.BREAK]) else 0), n)

    def finished(self, keys, text, codes):
        text = self._standing(text)
        return [(t[len(text):], b) for t, b in self.live.finished(list(keys) + list(codes)) if t.startswith(text)]

    def edge_mark(self, codes, w):
        hk = getattr(getattr(self, 'live', None), 'hk', None)
        if hk is not None and hk.owns(codes):
            return hk.edge_mark(codes, w)
        return edge_mark(codes, w)

    def idle(self):
        f = getattr(self.live, 'idle', None)
        if self.lwant is not None and self._lead_idle():
            return True
        if self.reply_live and self._rf_first():
            self._turn = not self._turn
            if self._turn:
                gw = getattr(self.live, 'give_way', None)
                if self._rf_idle(gw() if gw is not None else None):
                    return True
        P = self.people
        if P is not None and P.idle(self, True):
            return True
        if f is not None and f():
            return True
        if P is not None and P.idle(self, False):
            return True
        if self.told is not None and self.told.idle():
            return True
        return self._reply_idle()

    def warm(self):
        from homerow.keymap import KEY_OF
        if self.people is not None and self.people.left():
            return
        self._unlead()
        live, f = (self.live, self.base + self.session)
        if self.using:
            live.fr, self.using, self.cur = (self.pf, False, None)
        idle, paused = (getattr(live, 'idle', None) or (lambda: False), getattr(live, 'paused', None) or (lambda: ''))
        codes = [self.SPACE if c == ' ' else self.key(KEY_OF[c], 0) for c in self.WARM]
        live.set_front(f + self.ids('thanks\n'))
        for k in range(1, len(codes) + 1):
            live.keys(codes[:k])
            if k % 2:
                while idle():
                    pass
                paused()
        live.keys(codes + [self.BREAK])
        live.others(codes, 2, 6)
        live.final(codes)
        live.set_front(f)
        self.front = len(f)

def _home(kind, homes):
    named = isinstance(kind, str) and kind.startswith('search@')
    k = 'search' if kind == 'address' or (named and kind not in homes) else kind
    return k if k in homes else None

def _his_lines(tok, recs, homes, dev, cap, right=None):
    if not recs:
        return ([], {}, {})
    texts = [(t if right is None else right(t)) + '\n' for t, _ in recs]
    if hasattr(tok, 'encode_batch'):
        rids = [x.ids for x in tok.encode_batch(texts, add_special_tokens=False)]
    else:
        rids = [tok.encode(x, add_special_tokens=False).ids for x in texts]
    bar = not dev and sites_setting() > 0
    from homerow.sentence.sites import address
    stand = {}
    for i, (t, k) in enumerate(recs):
        if not (k == 'address' and bar and address(t)):
            stand.setdefault(_home(k, homes), []).append(i)
    return (rids, stand, {h: newest([rids[i] for i in ix], cap // 2) for h, ix in stand.items()})

def _give_back(e, recs, rids, stand, half):
    if not recs:
        return
    for h, ix in stand.items():
        P = e if h is None else e.places[h]
        P.session = [p for i in ix[len(ix) - half[h]:] for p in rids[i]]
        P.slens = [len(rids[i]) for i in ix[len(ix) - half[h]:]]
    on, tails = ({i for ix in stand.values() for i in ix}, {})
    for i, (t, k) in enumerate(recs):
        h = _home(k, e.places)
        before = tails[h] if h in tails else (e if h is None else e.places[h]).base[-8:]
        e.his(t, rids[i], before)
        if i in on:
            tails[h] = (before + rids[i])[-8:]
    if getattr(e.live, 'expect', None) is not None:
        e.live.expect.make()

def _kept(session, cap=SESSION):
    return session[-cap // 2:] if len(session) > cap else session

def _kept_lines(session, lens, cap=SESSION):
    gap = len(session) - sum(lens)
    lens = ([gap] if gap > 0 else []) + list(lens) if gap >= 0 else [len(session)]
    if len(session) <= cap:
        return (session, lens)
    k, n = (len(lens), 0)
    while k and n + lens[k - 1] <= cap // 2:
        k, n = (k - 1, n + lens[k - 1])
    if not n:
        return (_kept(session, cap), [len(_kept(session, cap))])
    return (session[len(session) - n:], lens[k:])

def _common(a, b):
    m = min(len(a), len(b))
    if a[:m] == b[:m]:
        return m
    c = 0
    while a[c] == b[c]:
        c += 1
    return c
STAND = {'‘': "'", '’': "'", '‚': "'", '‛': "'", 'ʼ': "'", '′': "'", '´': "'", '‹': "'", '›': "'", '“': '"', '”': '"', '„': '"', '‟': '"', '″': '"', '«': '"', '»': '"', '‐': '-', '‑': '-', '‒': '-', '–': '-', '—': '-', '―': '-', '−': '-', '•': '-', '×': 'x', '→': '-', '…': '.', '\u2028': '\n', '\u2029': '\n', '\x0b': '\n', '\x0c': '\n', '\x85': '\n'}

def standing(text, known):
    if all((c == ' ' or c == '\n' or known(c) is not None for c in text)):
        return text
    out = []
    for c in text:
        if c == ' ' or c == '\n' or known(c) is not None:
            out.append(c)
            continue
        t = STAND.get(c)
        if t is None:
            if c.isspace():
                t = ' '
            else:
                d = unicodedata.normalize('NFKD', c)[:1]
                t = d if d != c and (not d.isspace()) else '?'
        out.append(t if t in (' ', '\n') or known(t) is not None else '?')
    return ''.join(out)

def edge_mark(keys, w):
    from homerow.sentence import search as SD
    a = next((i for i, c in enumerate(w) if c.isalnum()), len(w))
    b = len(w) - next((i for i, c in enumerate(reversed(w)) if c.isalnum()), len(w))
    edge = [p for p in range(len(w)) if p < a or p >= b]
    code = SD.code_of(w) if edge else None
    if code is None:
        return False
    most = SD.SLIP_MAX_DISTANCE + 2
    keys, code = (bytes(keys), code.translate(SD.COLS))
    if max(keys, default=0) < SD.KNOWN:
        it = keys.translate(SD.COLS)
        slips = lambda c, x: SD._osa(it, c, most)
    else:
        slips = lambda c, x: _slips(SD, keys, c, x, most)
    d = slips(code, w)
    return 0 < d <= most and any((slips(code[:p] + code[p + 1:], w[:p] + w[p + 1:]) < d for p in edge))

def _slips(SD, keys, code, w, most):
    own = [chr(k - SD.KNOWN + 32) if k >= SD.KNOWN else None for k in keys]
    it = keys.translate(SD.UNKNOWN).translate(SD.COLS)
    m, big = (len(code), most + 1)
    before, prev = (None, [min(j, big) for j in range(m + 1)])
    for i in range(1, len(it) + 1):
        c = own[i - 1]
        cur = [big if c is not None else min(prev[0] + 1, big)] + [big] * m
        for j in range(1, m + 1):
            if c is not None:
                v = prev[j - 1] if w[j - 1] == c else big
            else:
                v = min(prev[j] + 1, prev[j - 1] + (code[j - 1] != it[i - 1]))
                if i > 1 and j > 1 and (own[i - 2] is None) and (it[i - 1] == code[j - 2]) and (it[i - 2] == code[j - 1]):
                    v = min(v, before[j - 2] + 1)
            cur[j] = min(v, cur[j - 1] + 1, big)
        before, prev = (prev, cur)
    return prev[m]

def line_class(L):

    def agrees(t, text):
        a, b = (t, text) if len(t) >= len(text) else (text, t)
        return a.startswith(b) and (len(a) == len(b) or a[len(b)] in ' \n' or b[-1:] in (' ', '\n', ''))

    class Line(L.Live):
        pinned = ''

        def pin(self, text):
            if text == self.pinned:
                return
            if not text.startswith(self.pinned):
                self.states.clear()
                self.job = self.other = None
                self.pinned = text
                return
            if hasattr(self, 'settle_job'):
                self.settle_job()
            elif hasattr(self, 'finish'):
                self.finish()
            self.pinned = text
            for k in list(self.states):
                S = self.states[k]
                keep = [h for h in S.pool if agrees(h.text, text)]
                if not keep:
                    del self.states[k]
                elif len(keep) < len(S.pool):
                    S.pool = keep

        def goes_on(self, text):
            return lambda t: agrees(t, text)

        def others(self, codes, j, n):
            ws = [w for w in L.words_of_keys(codes) if w != ('', [])]
            if j >= len(ws) or not ws[j][1]:
                return []
            S0 = self.state(ws[:j])
            window = 14.0
            kept = (self.beam, self.inner, self.delta)
            cut = getattr(self, 'cut', None)
            self.beam, self.inner, self.delta = (16, 48, window)
            if cut is not None:
                self.cut = window
            try:
                S1 = self._read(S0, ws, j)
            finally:
                self.beam, self.inner, self.delta = kept
                if cut is not None:
                    self.cut = cut
            pool, end = (list(S1.pool), getattr(self, 'word_end', None))
            if end is not None and pool:
                e = end(S1, ws[j + 1][0] if j + 1 < len(ws) else '')
                pool = sorted(zip(pool, e), key=lambda x: -(x[0].b + x[1]))
                bar = pool[0][0].b + pool[0][1] - window
                if getattr(L, 'KEEP_SCORES', False):
                    self.scored = (j, [(h, x) for h, x in pool if h.b + x >= bar])
                pool = [h for h, x in pool if h.b + x >= bar]
            elif getattr(L, 'KEEP_SCORES', False):
                self.scored = (j, [(h, 0.0) for h in pool])
            heads = sorted({h.text for h in self._onward(S0, ws[j][0]).pool}, key=len, reverse=True)
            out = []
            for h in pool:
                head = next((t for t in heads if h.text.startswith(t)), '')
                w = h.text[len(head):].lstrip(' \n')
                hk = getattr(self, 'hk', None)
                em = hk.edge_mark if hk is not None and hk.owns(ws[j][1]) else edge_mark
                if w and ' ' not in w and ('\n' not in w) and (w not in out) and (not em(ws[j][1], w)):
                    out.append(w)
            return out[:n]
    return Line

def slip_table(S, R, here, scale, cscale, spell):
    from homerow import keymap as KM
    hand = getattr(KM, 'HAND', '') or '' if getattr(KM, 'HAND_ROWS', 'all') in ('', 'all') else ''
    if scale <= 0:
        return None
    from homerow.sentence import sliptab as ST, slipctxtab as SCT
    if hand:
        got = _part('hand slip tables', lambda: (json.load(open(os.path.join(here, 'sliptab-%s.json' % hand))), SCT.load(os.path.join(here, 'slipctx-%s.npz' % hand)) if cscale > 0 else None))
        if got is None:
            return None
        T, C = got
    else:
        T, C = (json.load(open(os.path.join(here, 'sliptab.json'))), None)
    if cscale > 0:
        gaps = _part('key timing', SCT.Gaps) if os.environ.get('HOMEROW_SENT_SLIPCTX_TIMING', '').strip() not in ('', '0') else None
        which = _part('exact key', SCT.WhichKey) if os.environ.get('HOMEROW_SLIPS_ONLINE_WHICH', '').strip() not in ('', '0') else None
        spaces = None
        if os.environ.get('HOMEROW_SENT_SPACES', '').strip() not in ('', '0'):
            from homerow.sentence import slipspace as SSP
            spaces = _part('spaces', SSP.Rates, buckets=gaps.n if gaps is not None else None)
        stay = None
        if os.environ.get('HOMEROW_SENT_STAY', '').strip() not in ('', '0'):
            from homerow.sentence import slipstay as SY
            stay = _part('slips caught', SY.Stay)
            if stay is not None:
                cscale, scale = (stay.cover, 1.0)
        order = _part('close keys', SCT.Order) if gaps is None and (not hand) and (os.environ.get('HOMEROW_SENT_SMASH', '').strip() not in ('', '0')) else None
        tab = SCT.CtxTab(T, scale=cscale, KEY0=R.KEY0, KNOWN=S.KNOWN, SP=S.SP, timing=gaps is not None and (os.environ['HOMEROW_SENT_SLIPCTX_TIMING'].strip() != 'space' or 'space'), gaps=gaps, which=which, spaces=spaces, stay=stay, sc=os.environ.get('HOMEROW_SENT_SLIPCTX_SC', '').strip() not in ('', '0'), ctx=C, order=order)
        tab.space_scale = scale
    else:
        tab = ST.Tab(T, scale=scale, KEY0=R.KEY0, KNOWN=S.KNOWN, SP=S.SP)
    if hand:
        tab.marks = tuple(sorted({R.KEYIDX[KEY_OF[c]] for c in ',.?\'"' if c in KEY_OF}))
    if spell:
        tab.spelling(ST.contracted(spell, os.path.join(here, 'contractions.tsv')), {c: R.KEYIDX[k] for c, k in KEY_OF.items() if c.isalpha() and c.islower()}, apos=None if "'" in KEY_OF else S.CODE.get("'"))
    return tab

def memory_setting():
    raw = (os.environ.get('HOMEROW_SENT_MEMORY') or '').strip()
    if not raw or raw.lower() in ('0', 'off', 'none', 'null', '[]'):
        return None
    if raw.lower() == 'default':
        return MEMORY
    try:
        ms = json.loads(raw)
        num = lambda x: isinstance(x, (int, float)) and (not isinstance(x, bool)) and math.isfinite(x)
        if not (isinstance(ms, list) and len(ms) in (3, 4) and num(ms[0]) and all((isinstance(x, list) and x and (len(x) == len(ms[1])) and all(map(num, x)) for x in ms[1:]))):
            raise ValueError("not the memory's settings")
    except ValueError as e:
        off('memory setting', e)
        return None
    return ms
WORDS = (8.0, 3.0, 0.0)

def words_setting():
    raw = (os.environ.get('HOMEROW_SENT_WORDS') or '').strip()
    if not raw or raw.lower() in ('0', 'off', 'none'):
        return None
    if raw.lower() == 'default':
        return WORDS
    try:
        v = [float(x) for x in raw.split(',')]
        if not all((math.isfinite(x) for x in v)):
            raise ValueError('not a number')
    except ValueError as e:
        off('words setting', e)
        return None
    v = tuple((v + [0.0, 0.0])[:3])
    return v if any(v) else None
SITES = 0.5

def sites_setting():
    raw = (os.environ.get('HOMEROW_SENT_SITES') or '').strip()
    if not raw or raw.lower() in ('0', 'off', 'none'):
        return 0.0
    if raw.lower() == 'default':
        return SITES
    try:
        v = float(raw)
        if not 0.0 <= v < 1.0:
            raise ValueError('a share is between 0 and 1')
    except ValueError as e:
        off('sites setting', e)
        return 0.0
    return v

def open_engine():
    folder = _path(os.environ['HOMEROW_SENT_MODEL']) if os.environ.get('HOMEROW_SENT_MODEL') else ''
    if not folder or not os.path.isdir(folder):
        raise FileNotFoundError("HOMEROW_SENT_MODEL: the sentence model's folder")
    del OFF[:]
    for f in ('config.json', 'tokenizer.json'):
        _model_file(folder, f)
    from homerow.sentence import live as L, search as S, memory as M, model, rows as R
    import mlx.core as mx
    mx.set_cache_limit(int(os.environ.get('HOMEROW_SENT_CACHE_MB') or 1024) << 20)
    w, tok = model.load(folder)
    enc = lambda s: tok.encode(s, add_special_tokens=False).ids
    first = getattr(model, 'first_token', None)
    end = first(w, tok) if first is not None else tok.token_to_id('<|endoftext|>')
    mem = None
    texts = _files('HOMEROW_SENT_TEXT')
    ms = memory_setting()
    mem = M.Memory(w.V, 'cpu', order=len(ms[1])) if ms else None
    texts = [(p, t) for p in texts for t in [_part('text', _text, p)] if t is not None]
    recs, given = ([], None)
    spelled = _spelled([t for _, t in texts], [t for t, _ in recs]) if os.environ.get('HOMEROW_SENT_SPELLED', '').strip() not in ('', '0') else None
    right = spelled.right if spelled is not None else None
    opening = os.environ.get('HOMEROW_SENT_OPENING', '').strip()
    opening = enc(opening + '\n') if opening else []
    if mem is not None:
        for p, t in texts:
            t = t if right is None else right(t)
            for chat in t.split('\n\n'):
                if chat.strip():
                    mem.add([end] + enc(chat + '\n') + [end])
        mem.set(ms[0], *map(tuple, ms[1:]))
    ntok = front_tokens()
    kinds = {x.strip().partition('=')[0] for x in os.environ.get('HOMEROW_SENT_PLACES', KINDS).split(',')} - {''}
    apps = os.environ.get('HOMEROW_SENT_APPS', '').strip() not in ('', '0')
    named = []
    homes = kinds | ({'launcher'} if apps else set())
    rids, stand, half = _his_lines(tok, recs, homes, None, min(SESSION, ntok) if ntok else SESSION, right)
    older = [recs[i][0] for i in stand.get(None, [])[:len(stand.get(None, [])) - half.get(None, 0)]]
    try:
        nblock = max(0, int(os.environ.get('HOMEROW_SENT_BLOCK', '').strip() or 0)) if ntok else 0
    except ValueError:
        nblock = 0
    block = []
    if nblock:
        wf = _path(os.environ.get('HOMEROW_SENT_WORDS_FILE') or os.path.join(folder, 'words.tsv'))
        fronts = [t for t in (_part('front', _text, q) for q in _files('HOMEROW_SENT_FRONT')) if t is not None]
        block = _part('block', vocab_block, [t for _, t in texts] + fronts + ['\n'.join((t for t, _ in recs))], enc, nblock, public_counts(wf), right) or []
    front, cap, newer = own_front(enc, end, ntok, older, right, opening, block)
    places = {}
    for x in os.environ.get('HOMEROW_SENT_PLACES', KINDS).split(','):
        kind, _, p = x.strip().partition('=')
        if kind:
            t = _part('place ' + kind, _text, _path(p)) if p else ''
            if t is None:
                p, t = ('', '')
            t = t.rstrip('\n')
            if p and t and ntok:
                places[kind] = [end] + opening + front_text(enc, [_path(p)], [], max(0, ntok - cap - len(opening)), 'place ' + kind, right)[0]
            else:
                places[kind] = [end] + opening + (enc((t if right is None else right(t)) + '\n') if t else []) if p else None
    if apps:
        from homerow.sentence import apps as AP
        places['launcher'] = [end] + enc(AP.front(AP.app_names()))
    slip = dict(S.SLIP, rate=float(os.environ.get('HOMEROW_SENT_RATE') or 0.01))
    S.TAB = None
    S.TAKES = os.environ.get('HOMEROW_SENT_TAKES', '1').strip() not in ('0',)
    scale = float(os.environ.get('HOMEROW_SENT_SLIPTAB') or 0)
    spell, real = ({}, frozenset())
    here = os.path.dirname(os.path.abspath(__file__))
    if os.environ.get('HOMEROW_SENT_SPELL', '').strip() not in ('', '0'):
        from homerow.sentence import sliptab as ST
        spell = ST.misspelled(os.path.join(here, 'misspelled.tsv'))
        real = ST.dictionary(os.path.join(here, 'dictionary.txt'))
    cscale = float(os.environ.get('HOMEROW_SENT_SLIPCTX') or 0)
    S.TAB = slip_table(S, R, here, scale, cscale, spell)
    limit = os.environ.get('HOMEROW_SENT_LIMIT', '0.12')
    live = line_class(L)(w, tok, memory=mem, beam=int(os.environ.get('HOMEROW_SENT_BEAM') or 4), inner=int(os.environ.get('HOMEROW_SENT_INNER') or 16), close=int(os.environ.get('HOMEROW_SENT_INNER_CLOSE') or 0), delta=float(os.environ.get('HOMEROW_SENT_DELTA') or 8.0), slip=slip, rho=float(os.environ.get('HOMEROW_SENT_RHO') or 0.8), cut=float(os.environ.get('HOMEROW_SENT_CUT') or 'inf'), apart=os.environ.get('HOMEROW_SENT_APART', '').strip() not in ('', '0'), lam=float(os.environ.get('HOMEROW_SENT_LAM') or 1.0), limit=float(limit) if limit.strip() else None)
    from homerow.sentence import union as UN
    live.union = None
    live.union_make = (lambda: _part('hand tables', UN.setup, live, here, scale, cscale, spell)) if UN.can_setup(here, scale, cscale) else None
    live.yields = os.environ.get('HOMEROW_SENT_IDLE_YIELD', '').strip() not in ('', '0')
    weights = words_setting()
    wfile = _path(os.environ.get('HOMEROW_SENT_WORDS_FILE') or os.path.join(folder, 'words.tsv'))
    if weights is not None:
        from homerow.sentence import words as WD
        d1, d2, d0 = weights
        live.words = _part('words', WD.load, wfile, d1, d2, d0=d0)
    if live.words is not None:
        live.words.half = float(os.environ.get('HOMEROW_SENT_KNOWN_HALF') or 0)
        live.words.sm = [float(x) for x in os.environ.get('HOMEROW_SENT_COUNTS', '').split(',') if x.strip()] or None
        if spell or real:
            live.words.bad, live.words.good = (frozenset(spell), real)
        for p, t in texts:
            live.own |= WD.words_in(t)
        for t in (_part('names', _text, p, 'replace') for p in _files('HOMEROW_SENT_NAMES')):
            for ln in (t or '').split('\n'):
                live.own |= WD.words_in(ln.split('\t')[0])
        for t in named:
            live.own |= WD.words_in(t)
    live.pause_sent = float(os.environ.get('HOMEROW_SENT_PAUSE_SENT') or 1)
    if live.pause_sent > 1:
        live.breaks = live.T.breaks(tok)
    v = os.environ.get('HOMEROW_SENT_SHOW_END', '').strip()
    try:
        live.show_end = float(v) if v else None
    except ValueError:
        live.show_end = None
    try:
        live.show_post = int(os.environ.get('HOMEROW_SENT_SHOW_POST', '').strip() or 0)
    except ValueError:
        live.show_post = 0
    live.show_post_cost = os.environ.get('HOMEROW_SENT_SHOW_POST_COST', '').strip() not in ('', '0')
    live.space = os.environ.get('HOMEROW_SENT_SPACE', '').strip() not in ('', '0')
    live.AGAINST = float(os.environ.get('HOMEROW_SENT_AGAINST') or 0)
    if os.environ.get('HOMEROW_SENT_BACK', '').strip() not in ('', '0'):
        from homerow.sentence import back as BK
        live.back = BK.Back(live)
    live.window = int(os.environ.get('HOMEROW_SENT_WINDOW', '').strip() or 0)
    expect = os.environ.get('HOMEROW_SENT_EXPECT', '')
    if expect.strip():
        from homerow.sentence import wordlist as WL
        if live.words is not None:
            ranks = live.words.top
        else:
            from homerow.sentence import words as WD
            ranks = getattr(_part('words', WD.load, wfile, 0.0, 0.0), 'top', None) or {}
        live.expect = WL.Expect(live.T.S, enc, WL.parse(expect), ranks)
        for t in [t for _, t in texts] + [_part('front', _text, p) for p in _files('HOMEROW_SENT_FRONT')]:
            if t is not None:
                live.expect.feed(t if right is None else right(t))
        live.expect.make()
    share = sites_setting()
    if share > 0:
        from homerow.sentence import sites as ST
        before = {}
        for p in _files('HOMEROW_DOMAINS'):
            before.update(_part('domains', ST.listed, p) or {})
        live.sites = ST.load(before, float(share))
    coding = (S.SP, R.NL, lambda k, s: R.KEY0 + 2 * R.KEYIDX[k] + s, lambda c: S.KNOWN + ord(c) - 32 if c in KEY_OF else S.CODE.get(c), lambda c: S.CODE.get(c))
    try:
        talk = max(0, int(os.environ.get('HOMEROW_SENT_CONVERSATION', '').strip() or 0))
    except ValueError:
        talk = 0
    fill = os.environ.get('HOMEROW_SENT_FILL', '').strip() not in ('', '0')
    try:
        mine = max(0, int(os.environ.get('HOMEROW_SENT_MINE', '').strip() or 0))
    except ValueError:
        mine = 0
    reply = None
    rlive = False
    e = Engine(live, tok, front, mem, coding, reply, places)
    e.off = OFF
    e.cap, e.spelled = (cap, spelled)
    _give_back(e, recs, rids, stand, half)
    if os.environ.get('HOMEROW_SENT_CONTACTS', '').strip():
        from homerow.sentence import contacts as CT
        e.told = _part('contacts', CT.told, os.environ['HOMEROW_SENT_CONTACTS'].strip())
    if os.environ.get('HOMEROW_SENT_HOSTS', '').strip() not in ('', '0'):
        from homerow.sentence import hosts as HS
        domains = [d for d in (_part('domains', HS.listed, p) for p in _files('HOMEROW_DOMAINS')) if d is not None]
        e.hosts = _part('hosts', HS.load, os.environ['HOMEROW_SENT_HOSTS'], domains)
    e.put_lists(None)
    e.given = given
    e.lines_given = len(recs)
    e.reply_live = rlive and reply is not None
    e.answers = reply.turns if reply is not None else 1
    e.talk, e.head = (talk if reply is not None else 0, 1 + len(opening))
    e.fill, e.mine, e.block = (fill, mine, block)
    if e.reply_live:
        reply.begin()
    e.start()
    if os.environ.get('HOMEROW_SENT_WARM', '1') not in ('', '0'):
        e.warm()
    return e
