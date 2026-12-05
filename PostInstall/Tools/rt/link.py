import sys,struct,hashlib,re; sys.path.insert(0, sys.argv[1]); from llvm import *
import tables
# argv: <this directory> <path without .metallib>. Links every function of the library that uses ray tracing
# or one of the builtins in builtins.ll, and works around one miscompiled store (fix_table_store).
mem=dict(members(RTLIB)); ctx=user=None; listing=[]; ISECT=[]; VISIBLE=[]
BUILTINS=open(sys.argv[1]+'/builtins.ll').read(); MISSING=set(re.findall(r'^define [^@\n]*@(air\.[\w.]+)\(', BUILTINS, re.M))
SetLinkage=fn('LLVMSetLinkage',None,V,C.c_int)
Verify=fn('LLVMVerifyModule',C.c_int,V,C.c_int,C.POINTER(C.c_char_p))
Opts=fn('LLVMCreatePassBuilderOptions',V); Run=fn('LLVMRunPasses',V,V,C.c_char_p,V,V); EMsg=fn('LLVMGetErrorMessage',C.c_char_p,V)
Write=fn('LLVMWriteBitcodeToMemoryBuffer',V,V); Start=fn('LLVMGetBufferStart',V,V); Size=fn('LLVMGetBufferSize',C.c_size_t,V)
def parse_ir(c,text,what):
    b2=text.encode(); m=V(); err=C.c_char_p()
    if fn('LLVMParseIRInContext', C.c_int, V, V, C.POINTER(V), C.POINTER(C.c_char_p))(c, MemBuf(b2,len(b2),b't'), C.byref(m), C.byref(err)): sys.exit(what+': '+err.value.decode()[:600])
    return m
def link(dst,src,what):
    if Link(dst,src): sys.exit('link failed: '+what)
# The library's functions do not have the same IR types as the user's air.intersect.* declarations (the acceleration
# structure is i8*, bool results are i8). Linking by name alone leaves a call through a function bitcast, which
# compiles but crashes the driver at dispatch encode. So each declaration gets an inlined adapter that converts.
TYPE=re.compile(r'(\{.*\}|<[^>]+>|%[\w.]+|\w+)((?: addrspace\(\d+\))?\*+)?')
def signature(text,name):
    m=re.search(r'^(?:declare|define) (.*?) @'+re.escape(name)+r'\((.*?)\)[^()]*(?:\{|$)', text, re.M)
    ret=re.search('(?:'+TYPE.pattern+')$', m[1])[0]
    params=[TYPE.match(x.strip())[0] for x in m[2].split(', ') if x.strip()]
    return ret,params
def fields(text,t):
    body=t if t.startswith('{') else re.search(r'^'+re.escape(t)+r' = type (\{.*\})$', text, re.M)[1]
    return body[1:-1].strip().split(', ')
def convert(body,v,x,y,tag,u,lib):
    """emit code turning value v of IR type x into type y; returns the new value"""
    if x==y: return v
    if x.endswith('*') and y.endswith('*'): body.append(f' %{tag} = bitcast {x} {v} to {y}')
    elif (x,y)==('i8','i1'): body.append(f' %{tag} = trunc i8 {v} to i1')
    elif (x,y)==('i1','i8'): body.append(f' %{tag} = zext i1 {v} to i8')
    elif x[0] in '%{' and y[0] in '%{':
        xs,ys=fields(lib,x),fields(u,y); assert len(xs)==len(ys), ('result shape differs',x,y); last='undef'
        for i,(p,q) in enumerate(zip(xs,ys)):
            body.append(f' %{tag}f{i} = extractvalue {x} {v}, {i}'); e=convert(body,f'%{tag}f{i}',p,q,f'{tag}c{i}',u,lib)
            body.append(f' %{tag}s{i} = insertvalue {y} {last}, {q} {e}, {i}'); last=f'%{tag}s{i}'
        return last
    else: sys.exit(f'cannot convert {x} to {y}')
    return '%'+tag
def adapter(u,thunk,uret,uargs,lib,decls,body):
    defs={}; todo=' '.join(decls+body+uargs+[uret])
    while todo:                                      # every named type used, and the types those are made of
        names=set(re.findall(r'%(?:struct|class|union)\.[\w.]+', todo))-set(defs); todo=''
        for t in names:
            m=re.search(r'^'+re.escape(t)+r' = type .*$', lib+'\n'+u, re.M); defs[t]=m[0] if m else t+' = type opaque'
            if m: todo+=' '+m[0].split('= type',1)[1]
    defs=list(defs.values())
    text='\n'.join(re.findall(r'^target .*$', u, re.M)+defs+decls+
        [f'define {uret} @{thunk}({", ".join(f"{x} %a{i}" for i,x in enumerate(uargs))}) alwaysinline {{']+body+['}'])+'\n'
    link(user, parse_ir(ctx,text,'adapter '+thunk), 'adapter '+thunk)
def libir(name): return ir(parse(ContextCreate(),bitcode(mem[name])))
# The Xe compiler gets one store wrong in the helper of Apple's builder that writes the primitive data table: in the
# block only thread 0 runs, the data offset reaches a scalar store as 0 (read back 0 on the GPU, though the copy that
# uses the same value lands correctly). Storing offset and size as one vector gives the right table.
HELPER=re.compile(r'^define internal fastcc void @_Z19encodePrimitiveData.*?^\}', re.M|re.S)
PAIR=re.compile(r'^  store i32 (%\w+), i32 addrspace\(1\)\* (%\w+), align 4[^\n]*\n(  (%\w+) = load i32, [^\n]*\n)  store i32 \4, i32 addrspace\(1\)\* (%\w+), align 4[^\n]*\n', re.M)
def fix_table_store(text, what):
    def helper(h):
        def pair(m):
            for p,field in ((m[2],0),(m[5],1)):
                assert re.search(re.escape(p)+r' = getelementptr inbounds %struct\.MTLSWBVHEncodeUniforms, [^\n]*i32 '+str(field)+r'\n', h[0]), 'unexpected table store in '+what
            return (m[3]+f'  %wexp0 = insertelement <2 x i32> undef, i32 {m[1]}, i32 0\n  %wexp1 = insertelement <2 x i32> %wexp0, i32 {m[4]}, i32 1\n'
                    f'  %wexpp = bitcast i32 addrspace(1)* {m[2]} to <2 x i32> addrspace(1)*\n  store <2 x i32> %wexp1, <2 x i32> addrspace(1)* %wexpp, align 4\n')
        body,n=PAIR.subn(pair,h[0]); assert n==1, 'primitive data table store not found in '+what
        return body
    return HELPER.subn(helper,text)
def constant(name): return int(re.search(r'constant i32 (\d+)', libir(name))[1])
def lower(old, name):
    """the function's bitcode with Apple's ray tracing and the missing builtins linked in, or None when it needs neither"""
    global ctx,user
    ctx=ContextCreate(); user=parse(ctx,bitcode(old))
    original={n for f,n,dc in funcs(user) if not dc}
    text,table=fix_table_store(ir(user),name)
    if table: ctx=ContextCreate(); user=parse_ir(ctx,text,'table store')
    # kernels that call through a visible function table get the library's visible functions linked in
    visible=bool(VISIBLE) and '!"air.visible_function_table"' in ir(user)
    if visible:
        for text,_ in VISIBLE: link(user, parse_ir(ctx,text,'visible function'), 'visible function')
        try: text=tables.emulate_visible(ir(user), [f for _,f in VISIBLE], name)
        except tables.Unsupported as e: sys.exit(str(e))
        ctx=ContextCreate(); user=parse_ir(ctx,text,'visible function table')
    ren={}; need_members=[]
    for f,n,decl in list(funcs(user)):
        if not (decl and n.startswith('air.') and 'intersect' in n): continue
        new='__air_raytracing_impl_'+n[4:].replace('.','_')
        special=re.match(r'air\.(de)?allocate_intersection_query(\..*)?$', n)
        if new not in mem and not special:
            if n=='air.get_null_intersection_function_table': continue
            sys.exit('no implementation in the runtime library for '+n)
        thunk='__wex_adapt_'+new; SetName(f,thunk.encode(),len(thunk)); ren[n]=(thunk,new,special)
    missing=[n for f,n,dc in funcs(user) if dc and n in MISSING]
    if not ren and not missing and not table and not visible: return None
    print(name,'lowered',list(ren)+missing+['primitive data table store']*table+['visible function table']*visible)
    for n,(thunk,new,special) in ren.items():
        u=ir(user); uret,uargs=signature(u,thunk)
        if special and special[1]:                       # deallocate: the query lives on the stack
            adapter(u,thunk,uret,uargs,'',[],[' ret void'])
        elif special:
            v=(special[2] or '').replace('.','_'); init='__air_raytracing_impl_intersection_query_data_init'+v
            lib=libir(init); _,iargs=signature(lib,init)
            data=max(constant('__air_raytracing_impl_intersection_query_data_alloc_size'+v), 464)   # generous on purpose
            stack=max(constant('__air_raytracing_impl_intersection_query_stack_alloc_size'+v), 4096)
            body=[f' %wexqd = alloca [{data} x i8], align 16',f' %wexqs = alloca [{stack} x i8], align 16',
                  f' %dp = getelementptr inbounds [{data} x i8], [{data} x i8]* %wexqd, i64 0, i64 0',
                  f' %sp = getelementptr inbounds [{stack} x i8], [{stack} x i8]* %wexqs, i64 0, i64 0',
                  f' call void @{init}(i8* %dp, i8* %sp)',f' %q = bitcast i8* %dp to {uret}',f' ret {uret} %q']
            adapter(u,thunk,uret,uargs,lib,[f'declare void @{init}({", ".join(iargs)})'],body); need_members.append(init)
        else:
            lib=libir(new); lret,largs=signature(lib,new)
            assert len(uargs)==len(largs), 'argument count differs: '+new
            body=[]; call=[f'{y} {convert(body,f"%a{i}",x,y,f"a{i}x",u,lib)}' for i,(x,y) in enumerate(zip(uargs,largs))]
            invoke=f'call {lret} @{new}({", ".join(call)})'
            if lret=='void': body+=[' '+invoke,' ret void']
            else:
                body.append(' %r = '+invoke); out=convert(body,'%r',lret,uret,'out',u,lib); body.append(f' ret {uret} {out}')
            adapter(u,thunk,uret,uargs,lib,[f'declare {lret} @{new}({", ".join(largs)})'],body); need_members.append(new)
    for new in need_members: link(user, parse(ctx,bitcode(mem[new])), new)
    # pull whatever the linked code still needs from the runtime library
    done=set(need_members)
    while True:
        need=[n for f,n,dc in funcs(user) if dc and n in mem and n not in done]
        need+=[n for n in re.findall(r'^@([\w.]+) = external', ir(user), re.M) if n in mem and n not in done]
        if not need: break
        for n in need: done.add(n); link(user, parse(ctx,bitcode(mem[n])), n); pass
    if any(dc and n in MISSING for f,n,dc in funcs(user)):
        link(user, parse_ir(ctx,'\n'.join(re.findall(r'^target .*$', ir(user), re.M))+'\n'+BUILTINS,'builtins'), 'builtins')
    takes_table='!"air.intersection_function_table"' in ir(user)
    if takes_table:
        for text,_ in ISECT:
            link(user, parse_ir(ctx,text,'intersection function'), 'intersection function')
        text=tables.emulate(ir(user), [f for _,f in ISECT], name)
        ctx=ContextCreate(); user=parse_ir(ctx,text,'function table')
        print(name,'function table over',[f['name'] for _,f in ISECT])
    if any(n=='air.get_null_intersection_function_table' for f,n,dc in funcs(user)):
        t='%struct._intersection_function_table_t'
        stub=(f'{chr(10).join(re.findall(r"^target .*$", ir(user), re.M))}\n{t} = type opaque\ndefine {t} addrspace(1)* @air.get_null_intersection_function_table() {{\n ret {t} addrspace(1)* null\n}}\n')
        link(user, parse_ir(ctx,stub,'null table'), 'null table')
    for f,n,dc in list(funcs(user)):
        if not dc and n not in original: SetLinkage(f,8)
    def check():
        e=C.c_char_p()
        if Verify(user,2,C.byref(e)): sys.exit(name+': linked module does not verify: '+e.value.decode()[:600])
    e=Run(user,b'always-inline',None,Opts())
    if e: sys.exit('inline: '+EMsg(e).decode())
    # Inlining marks the adapter's allocas as dead right where the adapter returned, but a query's storage has to
    # live on after allocate_intersection_query. Drop those lifetime markers.
    def keep_query_storage(f):
        body=f[0]; casts=re.findall(r'(%[\w.]+) = bitcast \[\d+ x i8\]\* %wexq[\w.]* to i8\*', body)
        for v in casts: body=re.sub(r'\n[^\n]*@llvm\.lifetime\.(?:start|end)[^\n]*i8\* '+re.escape(v)+r'\)[^\n]*', '', body)
        return body
    if 'wexq' in ir(user):
        t,_=re.subn(r'^define .*?^\}', keep_query_storage, ir(user), flags=re.M|re.S)
        ctx=ContextCreate(); user=parse_ir(ctx,t,'query storage')
    check(); print(name,'linked verify ok')
    assert not re.search(r'call [^\n]*? bitcast \([^\n]*\)\(', ir(user)), 'a call still goes through a function bitcast'
    s=ir(user); listing.append(s)
    left=re.findall(r'^@[\w.]+ = external .*$', s, re.M)
    if left: print(name,'unresolved globals', left)
    mb=Write(user); raw=C.string_at(Start(mb),Size(mb))
    if raw[:4]==b'\xde\xc0\x17\x0b': new=raw   # the writer already wraps Apple targets
    else:
        _,ver,off,_,cpu=struct.unpack_from('<5I',old,0); new=struct.pack('<5I',0x0B17C0DE,ver,20,len(raw),cpu)+raw
    return new+b'\0'*(-len(new)%16)

# metallib: header, function list (per function: NAME, HASH, OFFT, MDSZ ... ENDT), metadata, bitcode, tail sections
path=sys.argv[2]; b=open(path+'.metallib','rb').read()
size,flo,fls,pubo,pubs,privo,privs,bco,bcs = struct.unpack_from('<9Q', b, 0x10)
entries=[]; p=flo+4
for _ in range(struct.unpack_from('<I',b,flo)[0]):
    q=p+4; at={}
    while b[q:q+4]!=b'ENDT':
        length=struct.unpack_from('<H',b,q+4)[0]; at[b[q:q+4]]=(q+6,length); q+=6+length
    p+=struct.unpack_from('<I',b,p)[0]; entries.append(at)
out=bytearray(b[:bco]); blob=bytearray(); changed=0
def body_of(at):
    off=struct.unpack_from('<Q',b,at[b'OFFT'][0]+16)[0]; return b[bco+off:bco+off+struct.unpack_from('<Q',b,at[b'MDSZ'][0])[0]]
for at in entries:                       # intersection functions, for kernels that call them through a table
    if b[at[b'TYPE'][0]]==6:
        ISECT.append(tables.prepare(ir(parse(ContextCreate(),bitcode(body_of(at)))), b[at[b'NAME'][0]:sum(at[b'NAME'])-1].decode()))
for at in entries:                       # [[visible]] functions, for kernels that call them through a table
    if b[at[b'TYPE'][0]]==4:
        n=b[at[b'NAME'][0]:sum(at[b'NAME'])-1].decode()
        try: VISIBLE.append(tables.prepare_visible(ir(parse(ContextCreate(),bitcode(body_of(at)))), n))
        except tables.Unsupported as e: print(n,'visible function left out:',e)
for at in entries:
    name=b[at[b'NAME'][0]:sum(at[b'NAME'])-1].decode()
    off=struct.unpack_from('<Q',b,at[b'OFFT'][0]+16)[0]; length=struct.unpack_from('<Q',b,at[b'MDSZ'][0])[0]
    old=b[bco+off:bco+off+length]
    assert b[at[b'HASH'][0]:sum(at[b'HASH'])]==hashlib.sha256(old).digest(), 'unexpected metallib layout at '+name
    new=lower(old,name); changed+=new is not None; new=new or old
    struct.pack_into('<Q',out,at[b'OFFT'][0]+16,len(blob)); struct.pack_into('<Q',out,at[b'MDSZ'][0],len(new))
    out[at[b'HASH'][0]:sum(at[b'HASH'])]=hashlib.sha256(new).digest(); blob+=new
delta=len(blob)-bcs
struct.pack_into('<Q',out,0x10,size+delta); struct.pack_into('<Q',out,0x50,len(blob))
for tag in (b'HDYN',b'RLST'):
    i=out.find(tag,flo,pubo)
    if i>=0: struct.pack_into('<Q',out,i+6,struct.unpack_from('<Q',out,i+6)[0]+delta)
out+=blob+b[bco+bcs:]
open(path+'.linked.ll','w').write('\n'.join(listing)); open(path+'.linked.metallib','wb').write(out)
print('functions',len(entries),'linked',changed,'wrote',len(out))
