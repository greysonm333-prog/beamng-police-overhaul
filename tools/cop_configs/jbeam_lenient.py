"""Lenient jbeam / .pc parser (comments, missing or stray commas) and a .pc slot checker.

Usage: python3 jbeam_lenient.py <config.pc> <main part> <dir with the model's .jbeam files> [more dirs]
Walks the part tree from the main part and reports parts that don't fit their slot. Parts kept in the game's
common.zip (engines, bulbs, wheels) are only counted when their files were not extracted.
"""
import re,json,glob,sys,os
TOK=re.compile(r'\s+|//[^\n]*|/\*.*?\*/|"(?:[^"\\]|\\.)*"|[{}\[\]:,]|[^\s{}\[\]:,"]+',re.S)
def parse(text):
    toks=[t for t in TOK.findall(text) if t.strip() and not t.startswith('//') and not t.startswith('/*')]
    pos=[0]
    def val():
        t=toks[pos[0]];pos[0]+=1
        if t=='{':
            d={}
            while True:
                if toks[pos[0]]==',':pos[0]+=1;continue
                if toks[pos[0]]=='}':pos[0]+=1;return d
                k=val()
                while toks[pos[0]]==',':pos[0]+=1
                assert toks[pos[0]]==':',(k,toks[pos[0]:pos[0]+5]);pos[0]+=1
                d[k]=val()
        if t=='[':
            a=[]
            while True:
                if toks[pos[0]]==',':pos[0]+=1;continue
                if toks[pos[0]]==']':pos[0]+=1;return a
                a.append(val())
        if t.startswith('"'): return json.loads(t)
        if t in('true','false'): return t=='true'
        if t=='null': return None
        try: return float(t)
        except: return t
    return val()
def load_parts(dirs):
    parts={}
    for d in dirs:
        for f in glob.glob(d+'/**/*.jbeam',recursive=True):
            try: data=parse(open(f,encoding='utf-8-sig').read())
            except Exception as e: print('PARSEFAIL',f,e,file=sys.stderr);continue
            for name,p in data.items():
                if isinstance(p,dict): parts[name]=dict(p,_file=f)
    return parts
def slots_of(p):
    out={}
    for key in('slots','slots2'):
        rows=p.get(key) or []
        if not rows: continue
        head=rows[0]
        for r in rows[1:]:
            if isinstance(r,list) and r:
                if key=='slots': out[r[0]]=r[1] if len(r)>1 else ''
                else:
                    h=dict(zip(head,r)); out[h.get('name')]=(h.get('default',''),h.get('allowTypes') or [h.get('name')])
    return out
def slot_type(p):
    st=p.get('slotType')
    return st if isinstance(st,list) else [st]
def check(pcfile,parts,main):
    pc=parse(open(pcfile,encoding='utf-8-sig').read())['parts']
    errs=[];used=set();unknown=set()
    def walk(partname,depth=0):
        p=parts.get(partname)
        if p is None: errs.append(f'missing part {partname}');return
        for slot,spec in slots_of(p).items():
            default,allow=(spec if isinstance(spec,tuple) else (spec,[slot]))
            choice=pc.get(slot,default)
            if not choice: continue
            used.add(slot)
            q=parts.get(choice)
            if q is None: unknown.add(choice);continue
            if not set(allow)&set(slot_type(q)): errs.append(f'slot {slot}: part {choice} has slotType {q.get("slotType")}')
            walk(choice,depth+1)
    walk(main)
    unused=[k for k,v in pc.items() if v and k not in used]
    return errs,unused,unknown
if __name__=='__main__':
    dirs=sys.argv[3:]
    parts=load_parts(dirs)
    errs,unused,unknown=check(sys.argv[1],parts,sys.argv[2])
    print('errors:',errs);print('chosen but not reachable:',unused);print('parts outside the extract (common.zip):',len(unknown))
