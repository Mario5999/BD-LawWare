import shutil
from pathlib import Path
import os, subprocess, time, sys, hashlib, json, argparse
root=Path(__file__).resolve().parents[2]
psql=os.environ.get('PSQL') or shutil.which('psql') or (r'C:\Program Files\PostgreSQL\17\bin\psql.exe' if os.name == 'nt' else 'psql')
base=[psql,'-X','-q','-v','ON_ERROR_STOP=1']
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from safe_test_cluster import require_disposable_cluster
require_disposable_cluster(psql)
def run(sql, user=None):
 env=os.environ.copy()
 if user: env['PGUSER']=user
 p=subprocess.run(base+['-c',sql],capture_output=True,text=True,encoding='utf8',env=env)
 if p.returncode: raise RuntimeError(p.stderr)
 return p.stdout
if run("SELECT count(*) FROM lawware.usuario").strip().splitlines()[-2].strip()!='0':
 raise RuntimeError('Use exclusivamente una base de pruebas vacia y desechable')
s=(root/'tests'/'fixtures'/'concurrencia.sql').read_text(encoding='utf8')
p=subprocess.run(base,input=s,capture_output=True,text=True,encoding='utf8')
if p.returncode: raise RuntimeError(p.stderr)
parser=argparse.ArgumentParser()
parser.add_argument('--case',required=True,choices=['vinculo','revocacion'])
case=parser.parse_args().case
login=os.environ.get('PGRUNTIME','lawware_test_privacidad')
ctx="SET LOCAL app.user_id='90000000-0000-4000-8000-000000000001'; SET LOCAL app.service='race-test';"
def race(sql1,sql2,label):
 def start(sql,name):
  env=os.environ.copy(); env['PGUSER']=login; env['PGAPPNAME']=name
  return subprocess.Popen(base+['-c',sql],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,encoding='utf8',env=env)
 a=start(sql1,'lawware_race_a')
 # Esperar la siesta de la primera transaccion, que ya adquirio el bloqueo.
 for _ in range(100):
  if run("SELECT count(*) FROM pg_stat_activity WHERE application_name='lawware_race_a' AND wait_event='PgSleep'",user='postgres').strip().splitlines()[-2].strip() == '1':
   break
  if a.poll() is not None: raise RuntimeError('Primera sesion fallo: '+a.communicate()[1])
  time.sleep(.05)
 else: raise RuntimeError('La primera sesion no llego al punto de sincronizacion')
 b=start(sql2,'lawware_race_b')
 for _ in range(40):
  out=run("SELECT count(*) FROM pg_stat_activity WHERE application_name='lawware_race_b' AND wait_event_type='Lock'",user='postgres')
  if out.strip().splitlines()[-2].strip() == '1': break
  if b.poll() is not None: raise RuntimeError('La segunda sesion no espero un bloqueo: '+b.communicate()[1])
  time.sleep(.05)
 else: raise RuntimeError('No se observo bloqueo de la segunda sesion')
 ao,ae=a.communicate(timeout=10); bo,be=b.communicate(timeout=10)
 if a.returncode!=0 or b.returncode==0: raise RuntimeError(f'{label}: resultados inesperados {a.returncode} {b.returncode}: {ae} {be}')
 print(f'OK {label}: primera transaccion confirmada; segunda espero y fue rechazada')
 return be
link="SELECT lawware.fn_vincular_prerregistro('93000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_O_MAS');"
if case=='vinculo':
 a=f'BEGIN; {ctx} {link} SELECT pg_sleep(3); COMMIT;'
 b=f'BEGIN; {ctx} {link} COMMIT;'
 err=race(a,b,'vinculacion concurrente')
 if 'ya vinculado' not in err: raise RuntimeError(err)
else:
 run(f'BEGIN; {ctx} {link} COMMIT;',user=login)
def rev(id,sleep):
 return f"""BEGIN; {ctx}
 INSERT INTO lawware.consentimiento (id_consentimiento,id_presentacion,id_aviso,id_usuario,tipo_evento,id_evento_origen,mecanismo)
 VALUES ('{id}','93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','REVOCACION','94000000-0000-4000-8000-000000000001','PANEL_PRIVACIDAD');
 INSERT INTO lawware.consentimiento_finalidad(id_consentimiento,id_aviso,id_finalidad,autorizado)
 VALUES ('{id}','91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001',false);
 SELECT lawware.fn_sellar_evento_consentimiento('{id}',NULL); {sleep} COMMIT;"""
if case=='revocacion':
 err=race(rev('94000000-0000-4000-8000-000000000011','SELECT pg_sleep(3);'),rev('94000000-0000-4000-8000-000000000012',''),'revocacion concurrente')
 if 'ya fue revocada' not in err: raise RuntimeError(err)
print(run("SELECT rol_sesion_db, servicio_origen, count(*) FROM lawware.auditoria WHERE servicio_origen='race-test' GROUP BY 1,2"))
assert 'lawware_test_privacidad' in run("SELECT rol_sesion_db FROM lawware.auditoria WHERE servicio_origen='race-test' LIMIT 1")
print('OK atribucion session_user de login runtime')

# Reconstruccion independiente en Python del JSONB v1 y SHA-256 para las dos filas.
q="""SELECT json_build_object('id_consentimiento',c.id_consentimiento::text,'id_presentacion',c.id_presentacion::text,
'id_aviso',c.id_aviso::text,'correlacion',c.id_correlacion::text,'tipo_evento',c.tipo_evento,
'evento_origen',c.id_evento_origen::text,'mecanismo',c.mecanismo,
'fecha_utc',to_char(c.fecha_evento AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
'finalidades',(SELECT json_agg(json_build_object('id',cf.id_finalidad::text,'autorizado',cf.autorizado,
'fecha_utc',to_char(cf.fecha_decision AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"')) ORDER BY cf.id_finalidad::text)
FROM lawware.consentimiento_finalidad cf WHERE cf.id_consentimiento=c.id_consentimiento),
'hash',btrim(c.hash_evidencia)) FROM lawware.consentimiento c ORDER BY c.id_consentimiento"""
r=subprocess.run(base+['-At','-c',q],capture_output=True,text=True,encoding='utf8')
if r.returncode: raise RuntimeError(r.stderr)
def canonical(v):
 if isinstance(v,dict): return {k:canonical(v[k]) for k in sorted(v,key=lambda k:(len(k.encode('utf8')),k.encode('utf8')))}
 if isinstance(v,list): return [canonical(x) for x in v]
 return v
rows=r.stdout.strip().splitlines()
assert len(rows)==(2 if case=='revocacion' else 1)
for line in rows:
 data=json.loads(line); expected=data.pop('hash'); data['formato']=1
 encoded=json.dumps(canonical(data),ensure_ascii=False,separators=(', ',': ')).encode('utf8')
 if hashlib.sha256(encoded).hexdigest()!=expected: raise RuntimeError('Hash de evidencia no coincide con reconstruccion Python')
print('OK hashes reconstruidos con Python SHA-256:',case)
