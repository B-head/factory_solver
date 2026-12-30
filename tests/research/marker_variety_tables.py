"""Adds up the files of tests/research/marker_variety_pareto.py: kinds of plan reached, by set of axes.

usage: python3 -I tests/research/marker_variety_tables.py <pareto dir> [<unique.json>]

<unique.json> maps the file stem of one problem to the stems of the problems with the same LP
(explorer dumps repeat); without it every file counts. Record: docs/research/marker-variety.md.
"""
import json,glob,os,sys,collections,statistics as st
d=sys.argv[1]
uniq=json.load(open(sys.argv[2])) if len(sys.argv)>2 else [os.path.basename(f)[:-5] for f in glob.glob(d+'/*.json')]
V=('fine','mid','c4','c3')
rows=[];cls=collections.Counter();comp=collections.Counter();why=collections.Counter()
for stem in sorted(uniq):
    try: r=json.load(open(d+'/'+stem+'.json'))
    except FileNotFoundError: continue
    if r.get('error'): cls['error']+=1; continue
    np_=len(r['purchase_slots']); slots=np_+len(r['surplus_slots'])
    reached={}
    for p in r['plans']:
        cls[p['class']]+=p['combos']
        if p['class']=='vertex':
            k=p['kind']
            if k not in reached or p['min_marks']<reached[k][0]: reached[k]=(p['min_marks'],p['min_mask'])
    for k,(n,mask) in reached.items():
        b=bin(mask&((1<<np_)-1)).count('1'); l=n-b
        comp[('buy' if b else '')+('+' if b and l else '')+('left' if l else '') or 'none']+=1
    row={'id':r['id'],'slots':slots,'nk':len(r['kinds']),'reached':len(reached),'marks':[v[0] for v in reached.values()]}
    K=r['kinds']
    for v in V:
        E={i for i,k in enumerate(K) if k['efficient'][v]}
        row[v]=len(E); row[v+'_hit']=len(E&set(reached)); row[v+'_out']=len(set(reached)-E)
        B={(tuple(K[i]['import']),tuple(K[i]['surplus'])) for i in E}
        RB={(tuple(K[i]['import']),tuple(K[i]['surplus'])) for i in reached}
        row[v+'_b']=len(B); row[v+'_bhit']=len(B&RB)
        if v=='mid':
            rb_imp={tuple(K[i]['import']) for i in reached}
            for i in E-set(reached):
                books=(tuple(K[i]['import']),tuple(K[i]['surplus']))
                if books in RB: why['same books as a reached plan, other recipes']+=1
                elif K[i]['import'] and tuple(K[i]['import']) not in rb_imp: why['buys a set of materials no reached plan buys']+=1
                else: why['other surplus set']+=1
    rows.append(row)
print('unique problems',len(rows),'combos by class',dict(cls))
def pct(a,b): return '%5.1f%%'%(100*a/b) if b else '  n/a'
print('distinct reached kinds per problem: mean %.2f median %s max %d; ==1: %d'%(st.mean(r['reached'] for r in rows),st.median(r['reached'] for r in rows),max(r['reached'] for r in rows),sum(r['reached']==1 for r in rows)))
print('reached kinds total',sum(r['reached'] for r in rows))
for v in V:
    tot=sum(r[v] for r in rows); hit=sum(r[v+'_hit'] for r in rows); out=sum(r[v+'_out'] for r in rows)
    per=[r[v+'_hit']/r[v] for r in rows if r[v]]
    full=sum(1 for r in rows if r[v] and r[v+'_hit']==r[v])
    multi=[r for r in rows if r[v]>1]
    bt=sum(r[v+'_b'] for r in rows); bh=sum(r[v+'_bhit'] for r in rows)
    print('%-4s useful %6d reached %6d = %s | per problem mean %s median %s | all reached: %d (of them with >1 useful kind: %d of %d) | reached not useful %d | books %d/%d = %s'%(
        v,tot,hit,pct(hit,tot),pct(st.mean(per),1),pct(st.median(per),1),full,sum(1 for r in multi if r[v+'_hit']==r[v]),len(multi),out,bh,bt,pct(bh,bt)))
mk=collections.Counter(m for r in rows for m in r['marks'])
print('marks needed for a reached kind',sorted(mk.items()))
print('kind of marks on the smallest set',dict(comp))
print('mid-useful kinds not reached:',dict(why))
by=collections.defaultdict(list)
for r in rows: by[r['slots']//2*2].append(r)
for s in sorted(by):
    R=by[s]
    print('slots %2d-%2d problems %3d | reached %5.2f |'%(s,s+1,len(R),st.mean(r['reached'] for r in R)),' '.join('%s %6.1f/%4.2f'%(v,st.mean(r[v] for r in R),st.mean(r[v+'_hit'] for r in R)) for v in V))
json.dump(rows,open(d+'_rows.json','w'))
