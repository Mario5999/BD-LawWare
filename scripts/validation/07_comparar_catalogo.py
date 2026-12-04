import shutil
from pathlib import Path
import os, re, json, subprocess, sys
root=Path(__file__).resolve().parents[2]
psql=os.environ.get('PSQL') or shutil.which('psql') or (r'C:\Program Files\PostgreSQL\17\bin\psql.exe' if os.name == 'nt' else 'psql')
def query(q):
 r=subprocess.run([psql,'-X','-At','-v','ON_ERROR_STOP=1','-c',q],capture_output=True,text=True,encoding='utf8')
 if r.returncode: raise RuntimeError(r.stderr)
 return json.loads(r.stdout)
raw=(root/'diagrams'/'modelo_dbdiagram_v2_2.dbml').read_text(encoding='utf8')
tables={}
for m in re.finditer(r'(?m)^Table\s+(\w+)\s*\{',raw):
 i=m.end(); depth=1; j=i
 while depth and j<len(raw):
  depth+=(raw[j]=='{')-(raw[j]=='}'); j+=1
 body=re.sub(r'(?ms)^\s*indexes\s*\{.*?\n\s*\}', '',raw[i:j-1]); cols={}
 for line in body.splitlines():
  c=re.match(r'\s*(\w+)\s+(uuid|varchar(?:\(\d+\))?|char(?:\(\d+\))?|text|smallint|integer|int|boolean|timestamptz|inet|jsonb|numeric(?:\([^)]*\))?)(?=\s|$|\[)',line)
  if c: cols[c.group(1)]=c.group(2)
 tables[m.group(1)]=cols
cols=query("""SELECT coalesce(json_agg(json_build_array(c.relname,a.attname,format_type(a.atttypid,a.atttypmod)) ORDER BY c.relname,a.attnum),'[]') FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped WHERE n.nspname='lawware' AND c.relkind='r'""")
actual={(t,c):typ for t,c,typ in cols}
expected={(t,c):typ for t,cs in tables.items() for c,typ in cs.items()}
def norm(t):
 return t.replace('character varying','varchar').replace('character','char').replace('timestamp with time zone','timestamptz').replace('integer','int').replace('smallint','smallint')
errors=[]
for k in sorted(set(actual)|set(expected)):
 if k not in actual or k not in expected or norm(actual[k])!=norm(expected[k]): errors.append(f'columna {k}: SQL={actual.get(k)} DBML={expected.get(k)}')
def side(x):
 t,cs=x.strip().split('.',1); return (t,tuple(a.strip() for a in cs.strip('()').split(',')))
refs=set()
for line in raw.splitlines():
 if line.startswith('Ref: '):
  a,b=line[5:].split(' > '); refs.add((side(a),side(b)))
fks=query("""SELECT coalesce(json_agg(json_build_array(src.relname,ARRAY(SELECT a.attname FROM unnest(k.conkey) WITH ORDINALITY x(n,i) JOIN pg_attribute a ON a.attrelid=k.conrelid AND a.attnum=x.n ORDER BY x.i),dst.relname,ARRAY(SELECT a.attname FROM unnest(k.confkey) WITH ORDINALITY x(n,i) JOIN pg_attribute a ON a.attrelid=k.confrelid AND a.attnum=x.n ORDER BY x.i))),'[]') FROM pg_constraint k JOIN pg_class src ON src.oid=k.conrelid JOIN pg_class dst ON dst.oid=k.confrelid JOIN pg_namespace n ON n.oid=src.relnamespace WHERE k.contype='f' AND n.nspname='lawware'""")
realrefs={((a,tuple(b)),(c,tuple(d))) for a,b,c,d in fks}
for x in sorted(refs-realrefs): errors.append(f'FK solo DBML {x}')
for x in sorted(realrefs-refs): errors.append(f'FK solo SQL {x}')
files=[root/'sql'/'baseline'/'LawWare_v2_01_integridad.sql',root/'sql'/'baseline'/'LawWare_v2_02_seguridad_rls.sql',root/'sql'/'migrations'/'v2.1'/'01_migracion_trazabilidad_auditoria_v2_1.sql',root/'sql'/'migrations'/'v2.2'/'01_migracion_modelo_logico_v2_2.sql']
text='\n'.join(p.read_text(encoding='utf8') for p in files)
funcs=set(re.findall(r'(?i)CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+(?:lawware\.)?(\w+)\s*\(',text))
triggers=set(re.findall(r'(?i)CREATE\s+(?:CONSTRAINT\s+)?TRIGGER\s+(\w+)',text))-set(re.findall(r'(?i)DROP\s+TRIGGER\s+(\w+)',text))
installedfunc=set(query("SELECT coalesce(json_agg(p.proname),'[]') FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='lawware'"))
installedtrig=set(query("SELECT coalesce(json_agg(t.tgname),'[]') FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='lawware' AND NOT t.tgisinternal"))
for label,a,b in [('funciones',funcs,installedfunc),('triggers',triggers,installedtrig)]:
 if a!=b: errors.append(f'{label}: faltan={sorted(a-b)} extra={sorted(b-a)}')
disabled=query("SELECT coalesce(json_agg(t.tgname),'[]') FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='lawware' AND NOT t.tgisinternal AND t.tgenabled='D'")
unvalidated=query("SELECT coalesce(json_agg(k.conname),'[]') FROM pg_constraint k JOIN pg_class c ON c.oid=k.conrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='lawware' AND k.contype='f' AND NOT k.convalidated")
if disabled: errors.append(f'triggers deshabilitados: {disabled}')
if unvalidated: errors.append(f'FK no validadas: {unvalidated}')
print(json.dumps({'tablas':len(tables),'columnas_sql':len(actual),'columnas_dbml':len(expected),'fk_sql':len(fks),'fk_dbml':len(refs),'funciones':len(installedfunc),'triggers':len(installedtrig),'diferencias':errors},ensure_ascii=False,indent=2))
sys.exit(bool(errors))
