import sys

TIGHT = set('{}()[];,')


def is_quote_start(s, i):
    c = s[i]
    if c in '\'"':
        return True
    return (c in 'rR' and i + 1 < len(s) and s[i+1] in '\'"'
            and (i == 0 or not (s[i-1].isalnum() or s[i-1] in '_$')))


def skip_string(s, i):
    raw = False
    if s[i] in 'rR':
        raw = True
        i += 1
    q = s[i]
    triple = s[i:i+3] == q * 3
    delim = q * 3 if triple else q
    i += len(delim)
    while i < len(s):
        if s.startswith(delim, i):
            return i + len(delim)
        c = s[i]
        if c == '\\' and not raw:
            i += 2
            continue
        if c == '$' and not raw and s[i+1:i+2] == '{':
            i = skip_interp(s, i + 2)
            continue
        i += 1
    return i


def skip_interp(s, i):
    depth = 1
    while i < len(s) and depth:
        if is_quote_start(s, i):
            i = skip_string(s, i)
            continue
        if s[i] == '{':
            depth += 1
        elif s[i] == '}':
            depth -= 1
        i += 1
    return i


def minify(s):
    out, i, n, pending = [], 0, len(s), False
    last = ''

    def emit(chunk):
        nonlocal pending, last
        if pending and last and last not in TIGHT and chunk[0] not in TIGHT:
            out.append(' ')
        pending = False
        out.append(chunk)
        last = chunk[-1]

    while i < n:
        c = s[i]
        if c.isspace():
            pending = True
            i += 1
        elif s.startswith('//', i):
            j = s.find('\n', i)
            i = n if j == -1 else j
            pending = True
        elif s.startswith('/*', i):
            depth, i = 1, i + 2
            while i < n and depth:
                if s.startswith('/*', i):
                    depth += 1
                    i += 2
                elif s.startswith('*/', i):
                    depth -= 1
                    i += 2
                else:
                    i += 1
            pending = True
        elif is_quote_start(s, i):
            j = skip_string(s, i)
            emit(s[i:j])
            i = j
        else:
            emit(c)
            i += 1
    return ''.join(out) + '\n'


for path in sys.argv[1:]:
    with open(path, encoding='utf-8') as f:
        src = f.read()
    with open(path, 'w', encoding='utf-8') as f:
        f.write(minify(src))
    print('Dart ok:', path)
