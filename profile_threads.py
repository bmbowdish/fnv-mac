#!/usr/bin/env python3
# Where the port's CPU time goes, thread by thread: a macOS `sample` of the running game, with the translated guest
# functions (F_<address>) named from the decomp's build/units.json (the PDB names; `git submodule update --init decomp`).
#
#   python3 profile_threads.py --pid <pid> [--seconds 10]   sample the running game, then report
#   python3 profile_threads.py <sample.txt>                  report on a sample taken earlier (sample <pid> 10 -file x)
#
# For each thread: how much of the time it was busy (not blocked in a wait), and that busy time split into rendering
# (the Direct3D 9 bridge, Metal and the GPU driver), the heap, audio, file I/O, other runtime code and the game's own
# translated code. Then the guest functions that took the most of it, counting a function whenever it is on the stack
# (inclusive), and the ones that took most of it themselves (self).

import argparse, collections, json, os, re, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))

# A blocked thread's top frame: these are waits, not work.
IDLE = re.compile(r'^(__psynch_cvwait|__psynch_mutexwait|__psynch_rw_\w+|__semwait_signal|semaphore_\w*wait\w*|'
                  r'mach_msg\w*|__workq_kernreturn|kevent\w*|__ulock_wait\w*|__select|poll|__sigsuspend\w*|'
                  r'__wait4|__accept|__recvfrom|__sleep|nanosleep|usleep|swtch_pri|thread_switch|start_wqthread|'
                  r'_pthread_wqthread)$')

# Busy time is put in the first of these whose pattern matches a frame on the stack (symbol or library), outermost
# first, so time the game spends inside the D3D9 bridge counts as rendering and not as game code.
CATEGORIES = [
    ('render', re.compile(r'd3d9|D3D9|Direct3D|mtlr_|mtl_|Metal|MTL|AGX|IOGPU|IOAccel|QuartzCore|CAMetal|sm3msl|'
                          r'dxbc|spirv|MetalFX|GPU', re.I)),
    ('audio', re.compile(r'dsound|DirectSound|xaudio|CoreAudio|AudioToolbox|AudioUnit|AUHAL|HALC_|dshow|mmio', re.I)),
    ('heap', re.compile(r'\bmi_|mimalloc|gheap|N_fnv_mem_|malloc|free\b|_platform_mem', re.I)),
    ('file I/O', re.compile(r'fastload|ReadFile|CreateFile|__pread|__read_nocancel|\bread\b|pread|fread|fopen', re.I)),
]

FRAME = re.compile(r'^(?P<lead>[ +!:|]*)(?P<n>\d+)\s+(?P<sym>.*?)(?:\s+\(in (?P<lib>[^)]+)\))?(?:\s+\+\s+\S+)?'
                   r'(?:\s+\[0x[0-9a-fx,]+\])?(?:\s+\S+:\d+)?\s*$')
THREAD = re.compile(r'^\s*(?P<n>\d+)\s+Thread_(?P<id>\d+)(?::?\s*(?P<name>.*))?$')
GUEST = re.compile(r'^F_([0-9a-fA-F]+)$')


def demangle(s):
    """Enough of MSVC's name mangling for a readable Class::Method."""
    if not s.startswith('?'):
        s = re.sub(r'@\d+$', '', s.lstrip('_@'))   # C names: _cdecl, _stdcall@N, @fastcall@N
        return s.rsplit('_shell::', 1)[-1]            # fnv_<addr>::FUN_<addr>_shell::<name>: wrappers, the name
    special = {'0': '{ctor}', '1': '{dtor}', '2': 'operator new', '3': 'operator delete', '4': 'operator=',
               '_G': '{scalar deleting dtor}', '_E': '{vector deleting dtor}', '_7': '{vftable}', 'R': 'operator()',
               'A': 'operator[]', '8': 'operator==', '9': 'operator!='}
    body = s[1:]
    head = None
    if body.startswith('?'):
        for k in sorted(special, key=len, reverse=True):
            if body[1:].startswith(k):
                head = special[k]
                body = body[1 + len(k):]
                break
        if head is None:
            return s
    parts = body.split('@@', 1)[0].split('@')
    if head is None:
        head, parts = parts[0], parts[1:]
    scope = [p for p in parts if p and not p[0].isdigit() and not p.startswith('?')]
    if head == '{ctor}' and scope:
        head = scope[0]
    elif head == '{dtor}' and scope:
        head = '~' + scope[0]
    return '::'.join(list(reversed(scope)) + [head])


def load_names(path):
    names = {}
    try:
        units = json.load(open(path))['units']
    except (OSError, ValueError, KeyError):
        return names
    for u in units:
        for f in u.get('functions', []):
            names[int(f['address'], 16)] = demangle(f['symbol'])
        for sym, addr in u.get('symbols', {}).items():
            names.setdefault(int(addr, 16), demangle(sym))
    return names


class Thread:
    def __init__(self, tid, name, total):
        self.tid, self.name, self.total = tid, name, total
        self.busy = 0
        self.cat = collections.Counter()
        self.incl = collections.Counter()   # guest function -> busy samples with it on the stack
        self.self_ = collections.Counter()  # guest function -> busy samples where it is the innermost guest frame
        self.top = collections.Counter()    # top-of-stack symbol -> busy samples
        self.waits = collections.Counter()  # innermost guest function while blocked -> samples


def parse(path):
    """The call graph section of `sample` output: per thread, a tree of frames with sample counts."""
    threads, cur, stack, by_id = [], None, [], {}
    in_graph = False
    for raw in open(path, errors='replace'):
        line = raw.rstrip('\n')
        if line.startswith('Call graph:'):
            in_graph = True
            continue
        if not in_graph:
            continue
        if line.startswith('Total number in stack') or line.startswith('Sort by top of stack') \
                or line.startswith('Binary Images:'):
            break
        m = THREAD.match(line)
        if m and 'Thread_' in line and not line.lstrip().startswith('+'):
            name = (m.group('name') or '').strip()
            name = re.sub(r'\s*DispatchQueue_\d+:\s*', ' ', name).strip()
            while cur and stack:
                finish(cur, stack)
            # a thread seen again under a dispatch queue's name: the same thread, more of its samples
            cur = by_id.get(m.group('id'))
            if cur:
                cur.total += int(m.group('n'))
                if name and not cur.name:
                    cur.name = name
            else:
                cur = by_id[m.group('id')] = Thread(m.group('id'), name, int(m.group('n')))
                threads.append(cur)
            stack = []
            continue
        if cur is None or not line.strip():
            continue
        m = FRAME.match(line)
        if not m:
            continue
        depth = len(m.group('lead'))
        n = int(m.group('n'))
        sym = m.group('sym').strip()
        lib = m.group('lib') or ''
        while stack and stack[-1][0] >= depth:
            finish(cur, stack)
        stack.append([depth, n, sym, lib, 0])   # depth, count, symbol, library, samples in children
        if len(stack) > 1:
            stack[-2][4] += n
    # the last thread's open frames
    while cur and stack:
        finish(cur, stack)
    return threads


def finish(t, stack):
    """Pops the innermost open frame; its self samples (count minus children) are leaf samples of that path."""
    depth, n, sym, lib, kids = stack.pop()
    leaf = n - kids
    if leaf <= 0:
        return
    path = stack + [[depth, n, sym, lib, kids]]
    if IDLE.match(sym):
        guest = [f[2] for f in path if GUEST.match(f[2])]
        if guest:
            t.waits[int(GUEST.match(guest[-1]).group(1), 16)] += leaf
        return
    t.busy += leaf
    t.top[sym if not lib else f'{sym}  ({lib})'] += leaf
    cat = None
    for frame in path:
        text = frame[2] + ' ' + frame[3]
        for cname, pat in CATEGORIES:
            if pat.search(text):
                cat = cname
                break
        if cat:
            break
    guest = [int(GUEST.match(f[2]).group(1), 16) for f in path if GUEST.match(f[2])]
    if not cat:
        cat = 'game code' if GUEST.match(sym) else ('runtime' if guest else 'host')
    t.cat[cat] += leaf
    for a in set(guest):
        t.incl[a] += leaf
    if guest:
        t.self_[guest[-1]] += leaf


def report(threads, names, top, min_busy):
    def nm(a):
        return f'{a:08x} {names.get(a, "?")}'
    busy = sorted(threads, key=lambda t: -t.busy)
    total = max((t.total for t in threads), default=0)
    print(f'{len(threads)} threads, {total} samples each\n')
    print(f'{"busy":>6}  {"thread":<40} split of its busy time')
    for t in busy:
        if t.busy == 0:
            continue
        split = ', '.join(f'{c} {100 * k / t.busy:.0f}%' for c, k in t.cat.most_common())
        print(f'{100 * t.busy / max(t.total, 1):5.0f}%  {(t.name or "Thread_" + t.tid)[:40]:<40} {split}')
    for t in busy:
        if t.busy < min_busy * t.total / 100 or not t.incl:
            continue
        print(f'\n== {t.name or "Thread_" + t.tid}: busy {100 * t.busy / max(t.total, 1):.0f}% of {t.total} samples')
        print('  guest functions, inclusive (% of its busy time):')
        for a, k in t.incl.most_common(top):
            print(f'    {100 * k / t.busy:5.1f}%  {nm(a)}')
        print('  guest functions, self (time in it and the host code it calls, not in other guest functions):')
        for a, k in t.self_.most_common(top // 2):
            print(f'    {100 * k / t.busy:5.1f}%  {nm(a)}')
        if t.waits:
            print('  blocked, in (% of all its samples):')
            for a, k in t.waits.most_common(5):
                print(f'    {100 * k / t.total:5.1f}%  {nm(a)}')
        print('  top of stack:')
        for s, k in t.top.most_common(8):
            print(f'    {100 * k / t.busy:5.1f}%  {s[:110]}')


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('sample', nargs='?', help='output of `sample <pid> <seconds> -file <file>`')
    ap.add_argument('--pid', type=int, help='sample this process now')
    ap.add_argument('--seconds', type=int, default=10)
    ap.add_argument('--units', default=os.path.join(HERE, 'decomp', 'build', 'units.json'))
    ap.add_argument('--top', type=int, default=25)
    ap.add_argument('--min-busy', type=float, default=10, help='detail threads busy at least this %% of the time')
    a = ap.parse_args()
    path = a.sample
    if a.pid:
        fd, path = tempfile.mkstemp(suffix='.sample.txt')
        os.close(fd)
        subprocess.run(['sample', str(a.pid), str(a.seconds), '-mayDie', '-file', path],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
        print(f'sample: {path}', file=sys.stderr)
    if not path:
        ap.error('give a sample file or --pid')
    names = load_names(a.units)
    if not names:
        print(f'no names: {a.units} not found (git submodule update --init decomp)', file=sys.stderr)
    report(parse(path), names, a.top, a.min_busy)


if __name__ == '__main__':
    main()
