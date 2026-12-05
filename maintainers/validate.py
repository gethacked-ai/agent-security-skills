"""Local format/integrity checks, not an official validator or security certification.
Requires Python 3.10+ and PyYAML (maintainers only). No network.
"""
from pathlib import Path
import json, re, yaml
root = Path(__file__).resolve().parents[1]
expected = {'security-engineering','security-review','threat-modeling','cryptography','post-quantum-cryptography','software-supply-chain-security','ai-security'}
rows=[]
paths=sorted((root/'skills').glob('*/SKILL.md'))
assert {p.parent.name for p in paths} == expected
assert {p.stem for p in (root/'named-skills').glob('*.md')} == expected
assert not any(p.is_symlink() for p in root.rglob('*'))
for p in paths:
    text=p.read_text(); parts=text.split('---',2)
    assert parts[0]=='' and len(parts)==3, p
    data=yaml.safe_load(parts[1]); name=data['name']; desc=data['description']
    assert set(data)=={'name','description','metadata'}, p
    assert name==p.parent.name and len(name)<=64 and re.fullmatch(r'[a-z0-9]+(?:-[a-z0-9]+)*',name), p
    assert isinstance(desc,str) and 0<len(desc)<=1024, p
    assert all(isinstance(k,str) and isinstance(v,str) for k,v in data['metadata'].items()), p
    assert data['metadata']['version']=='4.0.0', p
    assert len(text.splitlines())<=500, p
    refs=set()
    for link in re.findall(r'\]\(([^)]+)\)', parts[2]):
        if link.startswith('references/'):
            q=(p.parent/link).resolve(); assert q.is_file() and q.is_relative_to(p.parent.resolve()), link; refs.add(q)
    actual=set((p.parent/'references').glob('*.md'))
    assert refs=={q.resolve() for q in actual}, p
    expected_export=re.sub(r'\]\(((?:references|scripts)/[^)]+)\)',lambda m:'](../skills/'+name+'/'+m[1]+')',text)
    assert (root/'named-skills'/f'{name}.md').read_text()==expected_export, name
    rows.append({'skill':name,'description_chars':len(desc),'lines':len(text.splitlines()),'words':len(text.split()),'references':len(refs)})
for p in list((root/'skills').rglob('*.md'))+list((root/'named-skills').glob('*.md')):
    for link in re.findall(r'\]\(([^)]+)\)',p.read_text()):
        if link.startswith(('references/','scripts/','../')):
            q=(p.parent/link).resolve(); assert q.is_file() and q.is_relative_to(root.resolve()), (p,link)
cases=json.loads((root/'evals/cases.json').read_text()); assert len({c['id'] for c in cases})==len(cases)
for c in cases:
    assert set(c['expected_primary']+c['acceptable_optional'])<=expected
    if 'fixture' in c: assert (root/'evals'/c['fixture']).exists()
assert {p.relative_to(root).as_posix() for p in (root/'skills').rglob('*.py')}=={'skills/software-supply-chain-security/scripts/nvd_daily.py'}
assert all(p.suffix in {'.md','.py'} for p in (root/'skills').rglob('*') if p.is_file())
print(json.dumps({'skills':rows,'case_count':len(cases),'status':'local structural checks passed'},indent=2))
