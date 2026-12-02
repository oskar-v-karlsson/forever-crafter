import re,html,json,glob,os,hashlib
out={}
for f in sorted(glob.glob('html/*.html')):
    p=os.path.basename(f)[:-5]
    raw=open(f,'rb').read()
    t=raw.decode()
    b=re.sub(r'<script.*?</script>|<style.*?</style>','',t,flags=re.S)
    b=re.sub(r'<(h[1-4])[^>]*>',r'\n## ',b)
    b=re.sub(r'<(li|p|br|div|tr)[^>]*>',r'\n',b)
    b=re.sub(r'<a [^>]*href="[^"]*wowhead\.com/forever/(spell|item)=(\d+)[^"]*"[^>]*>',r'[\1=\2]',b)
    b=re.sub(r'<[^>]+>','',b); b=html.unescape(b).replace('\u2060','')
    lines=[l.strip() for l in b.split('\n') if l.strip()]
    steps=[];cur=None;section=None
    for l in lines:
        if l.startswith('## '):
            section=l[3:]; mm=re.search(r'\((\d+)\s*-\s*(\d+)\)',section)
            if mm: cur=(int(mm[1]),int(mm[2]))
            continue
        m=re.fullmatch(r'(\d+)\s*-\s*(\d+)',l)
        if m: cur=(int(m[1]),int(m[2])); continue
        m=re.match(r'(?:or\s+)?(\d+)x\s*\[(spell)=(\d+)\]\s*(.+?)(?:\s+-\s+(.*))?$',l)
        if m and cur:
            steps.append(dict(frm=cur[0],to=cur[1],count=int(m[1]),kind=m[2],id=int(m[3]),name=m[4].strip(),
                              reagents=(m[5] or '').strip(),alt=l.lower().startswith('or ') ,section=section))
    out[p]=dict(url=f'https://www.wow-professions.com/forever/{p}-leveling-guide',
                sha256=hashlib.sha256(raw).hexdigest(),fetched='2026-11-21',steps=steps)
    print(p,len(steps),sum(s['kind']=='item' for s in steps))
for d in out.values():
    ns=[]
    for st in d['steps']:
        parts=re.split(r'\s+or\s+\[spell=(\d+)\]',st['name'])
        ns.append(dict(st,name=parts[0].strip()))
        for i in range(1,len(parts),2):
            ns.append(dict(st,id=int(parts[i]),name=parts[i+1].strip(),alt=True))
    d['steps']=ns
json.dump(out,open('guides_2026-11-21.json','w'),indent=1)
