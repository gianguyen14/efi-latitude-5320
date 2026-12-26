# Intersection function tables without function pointers (the Intel driver has none).
# The library's intersection functions are linked into every kernel that takes a table; the runtime's calls through a
# function pointer become a switch. The table is an ordinary buffer that rtshim.m fills:
#   u32 count @0 | u64 buffer address[31] @8 | u32 function id[count] @256      id: 0 empty, 1 opaque triangle, else crc32(name)
import re, sys, zlib
class Unsupported(Exception): pass
def function_id(name):
    i = zlib.crc32(name.encode()); assert i > 1, 'unusable function id for ' + name
    return i
def split_args(s):
    out, depth, cur = [], 0, ''
    for ch in s:
        depth += ch in '(<{[' ; depth -= ch in ')>}]'
        if ch == ',' and not depth: out.append(cur.strip()); cur = ''
        else: cur += ch
    return out + [cur.strip()] if cur.strip() else out
def prepare(text, name):
    """an intersection function's module -> (text to link, description); keeps only what the kernel needs"""
    md = dict(re.findall(r'^(!\d+) = (?:distinct )?!\{(.*)\}$', text, re.M))
    entry = md[re.search(r'^!air\.intersection = !\{(!\d+)\}', text, re.M)[1]]
    outputs, inputs = re.findall(r'(!\d+)', entry.split('@', 1)[1])[:2]
    kind = 'box' if '"air.bounding_box"' in entry else 'triangle' if '"air.triangle"' in entry else None
    if not kind: sys.exit(name + ': only bounding box and triangle intersection functions are supported')
    d = re.search(r'^define (.*?) @' + re.escape(name) + r'\((.*?)\)[^()]*\{$', text, re.M)
    ret = re.sub(r'^(?:\w+ )*(?=[<{%i])', '', d[1]) if not d[1].startswith(('<', '{', '%', 'i')) else d[1]
    params = [re.match(r'(<[^>]+>(?: addrspace\(\d+\))?\**|[%\w.]+(?: addrspace\(\d+\))?\**)', p)[1] for p in split_args(d[2])]
    outs = [re.search(r'!"air\.(\w+)"', md[x])[1] for x in re.findall(r'!\d+', md[outputs])]
    ins = []
    for x in re.findall(r'!\d+', md[inputs]):
        tags = [t for t in re.findall(r'!"air\.(\w+)"', md[x]) if t != 'function_constant']
        loc = re.search(r'!"air\.location_index", i32 (\d+)', md[x])
        ins.append((tags[0], int(loc[1]) if loc else None))
    assert len(ins) == len(params), name + ': metadata does not match the signature'
    new = '__wex_user_%08x' % function_id(name)
    text = re.sub(r'@' + re.escape(name) + r'(?![\w.])', '@' + new, text)
    text = re.sub(r'^!(?:air\.(?!function_constants)[\w.]+|llvm\.ident) = .*\n', '', text, flags=re.M)
    return text, dict(name=name, symbol=new, id=function_id(name), kind=kind, ret=ret, params=params, ins=ins, outs=outs)
# what Apple's runtime passes to a table entry: ten common values, then per kind. Which of [6] and [9] is which was
# measured on the GPU: [6] took the geometry indices, [9] the primitive indices.
COMMON = ['origin', 'direction', 'min_distance', 'max_distance', None, 'payload', 'geometry_id', 'geometry_intersection_function_table_offset', 'primitive_data', 'primitive_id']
def wrapper(f, sig, ret, types):
    """IR of one user function behind the runtime's signature 'types' returning 'ret'"""
    box = ret != 'i32'
    have = {n: (i, types[i]) for i, n in enumerate(COMMON) if n}
    if not box: have['distance'] = (10, types[10])
    for i in range(11, len(types)):
        if types[i] == '<2 x float>': have['barycentric_coord'] = (i, types[i]); have['front_facing'] = (i + 1, types[i + 1])
    table = types[4]; body = []; call = []
    for k, ((tag, loc), want) in enumerate(zip(f['ins'], f['params'])):
        if tag == 'buffer':
            space = re.search(r'addrspace\((\d+)\)', want)[1]; generic = f'i8 addrspace({space})*'
            body += [f' %t{k} = bitcast {table} %a4 to i8 addrspace(1)*', f' %g{k} = getelementptr i8, i8 addrspace(1)* %t{k}, i64 {8 + 8 * loc}',
                     f' %s{k} = bitcast i8 addrspace(1)* %g{k} to {generic} addrspace(1)*', f' %l{k} = load {generic}, {generic} addrspace(1)* %s{k}, align 8']
            if want == generic: call.append(f'{want} %l{k}')
            else: body.append(f' %v{k} = bitcast {generic} %l{k} to {want}'); call.append(f'{want} %v{k}')
        elif tag in have:
            i, got = have[tag]
            if got == want: call.append(f'{want} %a{i}')
            elif got == 'i1' and want == 'i8': body.append(f' %v{k} = zext i1 %a{i} to i8'); call.append(f'{want} %v{k}')
            elif got.endswith('*') and want.endswith('*'): body.append(f' %v{k} = bitcast {got} %a{i} to {want}'); call.append(f'{want} %v{k}')
            else: raise Unsupported(f'cannot pass {tag} as {want}')
        else: raise Unsupported(f'input [[{tag}]] is not available from this intersector')
    body.append(f' %r = call {f["ret"]} @{f["symbol"]}({", ".join(call)})')
    got = {}
    scalar = not f['ret'].startswith(('<{', '{', '%'))
    for i, o in enumerate(f['outs']):
        if scalar: got[o] = ('%r', f['ret'])
        else:
            fields = re.match(r'<?\{ (.*) \}>?$', f['ret'])[1].split(', ')
            body.append(f' %o{i} = extractvalue {f["ret"]} %r, {i}'); got[o] = (f'%o{i}', fields[i])
    def flag(o, default):
        if o not in got: return str(default)
        v, t = got[o]
        if t != 'i1': body.append(f' %b{o} = icmp ne {t} {v}, 0'); v = f'%b{o}'
        body.append(f' %z{o} = zext i1 {v} to i32'); return f'%z{o}'
    accept = flag('accept_intersection', 0); more = flag('continue_search', 1)
    body += [f' %m = shl i32 {more}, 1', f' %flags = or i32 {accept}, %m']
    if box:
        dist = got.get('distance', ('0.0', 'float'))[0]
        body += [f' %p0 = insertvalue {ret} undef, i32 %flags, 0', f' %p1 = insertvalue {ret} %p0, float {dist}, 1', f' ret {ret} %p1']
    else: body.append(' ret i32 %flags')
    head = f'define internal {ret} @{f["symbol"]}_w{sig}({", ".join(f"{t} %a{i}" for i, t in enumerate(types))}) alwaysinline {{'
    return '\n'.join([head] + body + ['}'])
def one_copy_of_each_constant(text):
    """linked functions bring their own copies of function constants the kernel has too; keep one per (name, index)"""
    listed = re.search(r'^!air\.function_constants = !\{(.*)\}$', text, re.M)
    if not listed: return text
    first = {}; keep = []
    for ref in re.findall(r'!\d+', listed[1]):
        m = re.search(r'^' + ref + r' = [^\n]*?(@[\w.]+), !"[^"]*", !"([^"]*)", i32 (\d+)', text, re.M); assert m, 'unreadable function constant ' + ref
        key = (m[2], m[3])
        if key not in first: first[key] = m[1]; keep.append(ref); continue
        text = re.sub(r'^' + re.escape(m[1]) + r' = [^\n]*\n', '', text, flags=re.M)
        text = re.sub(re.escape(m[1]) + r'(?![\w.])', first[key], text)
    return re.sub(r'^!air\.function_constants = .*$', '!air.function_constants = !{' + ', '.join(keep) + '}', text, flags=re.M)
# Visible function tables, the same way: a call through a pointer taken from a table becomes a switch over the library's
# [[visible]] functions with a fitting signature. The pointer is the function id from the table.
TY = r'(<[^>]+>(?: addrspace\(\d+\))?\**|\[[^\]]+\](?: addrspace\(\d+\))?\**|[%\w.]+(?: addrspace\(\d+\))?\**)'
ATTR = re.compile(r'^(?:(?:noundef|nonnull|zeroext|signext|nocapture|readonly|writeonly|readnone|noalias|inreg|"[^"]*"|align \d+|dereferenceable(?:_or_null)?\(\d+\))\s+)*')
VCALL = re.compile(r'^  (?:(%[\w.]+) = )?(?:tail |musttail |notail )?call ((?:(?:fast|nnan|ninf|nsz|arcp|contract|afn|reassoc) )*)([^@\n]+?) (%[\w.]+)\((.*)\)(?: #\d+)?(?:, ![^\n]*)?$', re.M)
def typed(s, what):
    m = re.match(TY, s)
    if not m: raise Unsupported(what + ': unreadable type in ' + s)
    rest = s[m.end():].strip()
    if re.search(r'\b(?:sret|byval)\b', rest): raise Unsupported(what + ': structures passed or returned in memory are not supported')
    return m[1], ATTR.sub('', rest + ' ').strip()
def prepare_visible(text, name):
    """a [[visible]] function's module -> (text to link, description)"""
    d = re.search(r'^define (.*?) @' + re.escape(name) + r'\((.*?)\)[^()]*\{$', text, re.M)
    ret = re.search(TY + r'$', d[1])[1]
    params = [typed(p, name)[0] for p in split_args(d[2])]
    new = '__wex_user_%08x' % function_id(name)
    text = re.sub(r'@' + re.escape(name) + r'(?![\w.])', '@' + new, text)
    text = re.sub(r'^!(?:air\.(?!function_constants)[\w.]+|llvm\.ident) = .*\n', '', text, flags=re.M)
    return text, dict(name=name, symbol=new, id=function_id(name), ret=ret, params=params)
def fits_call(f, ret, types):
    plain = lambda t: re.sub(r'(%[\w.]*?)(?:\.\d+)?(?= |\*|$)', r'\1', t)
    space = lambda t: re.findall(r'addrspace\(\d+\)', t)[-1:] 
    if plain(f['ret']) != plain(ret) or len(f['params']) != len(types): return False
    return all(plain(a) == plain(b) or (a.endswith('*') and b.endswith('*') and space(a) == space(b)) for a, b in zip(f['params'], types))
def emulate_visible(text, functions, what):
    """rewrite every call through a function pointer; the [[visible]] functions already linked into the module"""
    text = one_copy_of_each_constant(text)
    sigs = []; extra = []; reached = set()
    def call(m):
        if m[3].startswith('air_'): return m[0]     # Apple's runtime calling an intersection function table entry
        ret = re.search(TY + r'$', m[3].split(' (')[0])[1]
        args = [typed(a, what) for a in split_args(m[5])]
        types = [a[0] for a in args]
        fnty = f'{ret} ({", ".join(types)})*'
        key = (ret, tuple(types))
        if key not in sigs:
            sigs.append(key); n = len(sigs) - 1
            ps = ''.join(f', {t} %a{i}' for i, t in enumerate(types)); void = ret == 'void'
            cases = []; body = []
            for f in functions:
                if not fits_call(f, ret, types): continue
                j = len(cases); reached.add(f['name'])
                cases.append(f' i32 {f["id"] - (1 << 32) if f["id"] >= 1 << 31 else f["id"]}, label %c{j}')
                body.append(f'c{j}:'); pa = []
                for i, (want, got) in enumerate(zip(f['params'], types)):
                    if want == got: pa.append(f'{want} %a{i}')
                    else: body.append(f' %v{j}_{i} = bitcast {got} %a{i} to {want}'); pa.append(f'{want} %v{j}_{i}')
                invoke = f'call {f["ret"]} @{f["symbol"]}({", ".join(pa)})'
                body += [' ' + invoke, ' ret void'] if void else [f' %r{j} = {invoke}', f' ret {ret} %r{j}']
            if not cases: raise Unsupported(f'{what}: no [[visible]] function in this library has the signature {fnty}')
            extra.append('\n'.join([f'define internal {ret} @__wex_vcall{n}({fnty} %f{ps}) alwaysinline {{', f' %id64 = ptrtoint {fnty} %f to i64',
                ' %id = trunc i64 %id64 to i32', ' switch i32 %id, label %none [' + ''.join(cases) + ' ]'] + body +
                ['none:', ' ret void' if void else f' ret {ret} undef', '}']))     # an empty entry: undefined in Metal as well
        n = sigs.index(key)
        out = f'{m[1]} = ' if m[1] else ''
        return f'  {out}call {ret} @__wex_vcall{n}({fnty} {m[4]}{"".join(f", {t} {v}" for t, v in args)})'
    text = VCALL.sub(call, text)
    for f in functions: print(what, 'visible function', f['name'], 'reachable' if f['name'] in reached else 'matches no call here')
    text = as_buffers(own_table_functions(text, extra), 'visible_function_table')
    i = text.index('\nattributes #') if '\nattributes #' in text else len(text)
    return text[:i] + '\n' + '\n'.join(extra) + '\n' + text[i:]
def own_table_functions(text, extra):
    """the two table builtins, working on the buffer rtshim.m fills"""
    t = '%struct._visible_function_table_t addrspace(1)*'
    own = {'air.is_null_visible_function_table': f'define internal i1 @air.is_null_visible_function_table({t} %t) alwaysinline {{\n %c = icmp eq {t} %t, null\n ret i1 %c\n}}',
           'air.get_function_pointer_visible_function_table': f'''define internal i8* @air.get_function_pointer_visible_function_table({t} %t, i32 %i) alwaysinline {{
entry:
 %w = bitcast {t} %t to i32 addrspace(1)*
 %n = load i32, i32 addrspace(1)* %w, align 4
 %in = icmp ult i32 %i, %n
 br i1 %in, label %yes, label %no
yes:
 %at = add i32 %i, 64
 %x = zext i32 %at to i64
 %p = getelementptr i32, i32 addrspace(1)* %w, i64 %x
 %id = load i32, i32 addrspace(1)* %p, align 4
 %wide = zext i32 %id to i64
 %f = inttoptr i64 %wide to i8*
 ret i8* %f
no:
 ret i8* null
}}'''}
    for n, body in own.items():
        text, found = re.subn(r'^declare [^\n]*@' + re.escape(n) + r'\([^\n]*\n', '', text, flags=re.M)
        if found: extra.append(body)
    return text
def as_buffers(text, kind):
    """the table argument becomes a plain buffer at the same index"""
    return re.sub(r'!"air\.' + kind + r'", !"air\.location_index", i32 (\d+), i32 1, !"air\.read(?:_write)?"',
                  r'!"air.buffer", !"air.location_index", i32 \1, i32 1, !"air.read", !"air.address_space", i32 1, !"air.arg_type_size", i32 4, !"air.arg_type_align_size", i32 4', text)
CALL = re.compile(r'^  (%[\w.]+) = (?:tail )?call air_intersection (.+?) (%[\w.]+)\((.*)\)(?: #\d+)?$', re.M)
def emulate(text, functions, what):
    """rewrite a linked kernel that takes an intersection function table; functions already linked into it"""
    text = one_copy_of_each_constant(text)
    sigs = []; extra = []; reached = {}; refused = {}
    def call(m):
        ret, ptr = m[2], m[3]
        args = [re.sub(r' (?:noundef|zeroext)', '', a).rsplit(' ', 1) for a in split_args(m[4])]
        types = [a[0] for a in args]
        fnty = f'{ret} ({", ".join(types)})*'
        key = (ret, tuple(types))
        if key not in sigs:
            sigs.append(key); n = len(sigs) - 1; box = ret != 'i32'
            fits = []
            for f in functions:
                if (f['kind'] == 'box') != box: continue
                try: extra.append(wrapper(f, n, ret, types)); fits.append(f); reached.setdefault(f['name'], []).append(n)
                except Unsupported as e: refused[f['name']] = str(e)   # its tags differ from this call site's
            ps = ', '.join(f'{t} %a{i}' for i, t in enumerate(types)); pa = ', '.join(f'{t} %a{i}' for i, t in enumerate(types))
            d = [f'define internal {ret} @__wex_call{n}({fnty} %f, {ps}) alwaysinline {{', ' %id64 = ptrtoint ' + fnty + ' %f to i64', ' %id = trunc i64 %id64 to i32',
                 ' switch i32 %id, label %none [' + ''.join(f' i32 {f["id"] - (1 << 32) if f["id"] >= 1 << 31 else f["id"]}, label %c{j}' for j, f in enumerate(fits)) + ' ]']
            for j, f in enumerate(fits): d += [f'c{j}:', f' %r{j} = call {ret} @{f["symbol"]}_w{n}({pa})', f' ret {ret} %r{j}']
            d += ['none:']   # empty or mismatched entry: reject this candidate and keep searching
            d += [' ret i32 2' if not box else f' ret {ret} {{ i32 2, float 0.000000e+00 }}', '}']
            extra.append('\n'.join(d))
        n = sigs.index(key)
        return f'  {m[1]} = call {ret} @__wex_call{n}({fnty} {ptr}, {", ".join(" ".join(a) for a in args)})'
    text = CALL.sub(call, text)
    for f in functions:
        n = f['name']
        print(what, 'table function', n, f'reachable from {len(reached[n])} call site(s)' if n in reached else 'NOT callable here (rejects): ' + refused.get(n, 'no call site of its kind'))
    assert 'call air_intersection' not in text, 'a table call was not rewritten in ' + what
    text = as_buffers(own_table_functions(text, extra), 'intersection_function_table')
    i = text.index('\nattributes #') if '\nattributes #' in text else len(text)
    return text[:i] + '\n' + '\n'.join(extra) + '\n' + text[i:]
