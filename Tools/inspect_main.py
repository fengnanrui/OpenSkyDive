"""Audit the four pinned main trees without checking out or executing their code.

Usage: python3 Tools/inspect_main.py .build/refs20261225
Fetch each missing repo with git clone --no-checkout --branch main first.
"""
from collections import Counter
from pathlib import Path
import hashlib, re, subprocess, sys

revisions = {
    'StoicEnso/opensky-computer-use': '3318dc3f524a0be303ec8a36352f60fb3176b80a',
    'walidboulanouar/freefall': '75d63e7e1f99df2296146b94af78bedbc91690fe',
    'Steelman-Labs/open-skydive': '62e4c2442c878ee4d99da22e854316488d9fe279',
    'openskydive/skydive': '8050420ea75d7b5515e9187decbaf9e8e4dfdc2b',
}
patterns = {
    'observe': 'obser|snapshot|screenshot|axelement|uiautomation|accessibility|axnode|frame_rect',
    'voice': 'speech|voice|audio|microphone|transcri|vad|silence',
    'yield': 'interrupt|pause|cancel|abort|generation|takeover|yield|invalida|ticket',
    'guard': 'credential|confirm|authoriz|permission|denied|secure|password|redact|sensitiv|approv|consent',
    'act': 'invoke|click|drag|scroll|press|dispatch|setvalue|paste|actuat',
    'context': 'history|compress|turns|summary|token|budget|evidence',
    'progress': 'repeat|unchanged|retry|retries|stale|stuck|progress|reconcile|verified|timeout',
}
rules = [(name, re.compile(pat, re.I)) for name,pat in patterns.items()]
extensions = set('py swift rs mjs js ts sh command cmd ps1 rb qml html css'.split())
root = Path(sys.argv[1])
with (root/'lines.tsv').open('w') as trace, (root/'files.tsv').open('w') as index:
    print('repo\tpath\tline\tsha256\ttopics', file=trace)
    print('repo\tpath\tclass\tlines\tblob\ttopic counts',file=index)
    for repo,rev in revisions.items():
        folder=root/repo.split('/')[1]
        rows=subprocess.check_output(['git','ls-tree','-rz',rev],cwd=folder)
        totals=Counter()
        with subprocess.Popen(['git','cat-file','--batch'], cwd=folder,
                              stdin=subprocess.PIPE,stdout=subprocess.PIPE) as cat:
            for row in rows.split(b'\0')[:-1]:
                meta,name=row.decode().split('\t',1)
                mode,kind,oid=meta.split()
                counts=Counter()
                n=0
                category=kind
                if kind=='blob':
                    cat.stdin.write((oid+'\n').encode())
                    cat.stdin.flush()
                    size=int(cat.stdout.readline().split()[2])
                    data=cat.stdout.read(size)
                    assert len(data)==size and cat.stdout.read(1)==b'\n'
                    try:
                        if b'\0' in data:
                            raise ValueError()
                        lines=data.decode('utf-8').splitlines()
                    except ValueError:
                        category='binary'
                    else:
                        source=name.rsplit('.',1)[-1] in extensions or Path(name).name in ('Makefile','AppRun') or data.startswith(b'#!')
                        category='source' if source else 'other'
                        for n,line in enumerate(lines,1):
                            flags=[k for k,r in rules if r.search(line)]
                            counts.update(flags)
                            print(repo,name,n,hashlib.sha256(line.encode()).hexdigest(),','.join(flags),sep='\t',file=trace)
                totals[category]+=1
                totals[category+'_lines']+=n
                print(repo,name,category,n,oid,','.join('%s=%s'%p for p in sorted(counts.items())),sep='\t',file=index)
            cat.stdin.close()
        assert cat.returncode==0
        print(repo,dict(totals))
