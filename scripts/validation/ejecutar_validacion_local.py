"""Instalación y pruebas exclusivamente en el clúster local del proyecto."""
import shutil
from pathlib import Path
import hashlib
import os
import subprocess
import sys
import uuid

root = Path(__file__).resolve().parents[2]
workspace = root.parent
psql = os.environ.get('PSQL') or shutil.which('psql') or (r'C:\Program Files\PostgreSQL\17\bin\psql.exe' if os.name == 'nt' else 'psql')
env = os.environ.copy()
if env.get('PGHOST') != '127.0.0.1' or env.get('PGPORT') != '55439':
    raise SystemExit('Se requiere el clúster local aislado 127.0.0.1:55439.')
if (env.get('PGHOSTADDR') not in (None, '', '127.0.0.1')
        or any(env.get(key) for key in ('PGSERVICE', 'PGSERVICEFILE', 'PGOPTIONS'))):
    raise SystemExit('Retire PGHOSTADDR no local, PGSERVICE, PGSERVICEFILE y PGOPTIONS antes de probar.')
env.update(PGUSER='postgres', PGDATABASE='postgres')
base = [psql, '-X', '-q', '-v', 'ON_ERROR_STOP=1']


def cmd(args, user='postgres', database='postgres'):
    selected = env.copy()
    selected.update(PGUSER=user, PGDATABASE=database)
    print('COMANDO:', ' '.join(str(x) for x in args), 'USUARIO:', user, 'BD:', database, flush=True)
    result = subprocess.run(args, env=selected, cwd=root, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, encoding='utf8', errors='replace')
    print(result.stdout, flush=True)
    if result.returncode:
        raise RuntimeError(f'Código {result.returncode} en {args}')
    return result.stdout


actual = cmd(base + ['-At', '-c', 'SHOW data_directory']).strip()
expected = workspace / '_local' / 'temporary' / 'pg-local'
if os.path.normcase(os.path.realpath(actual)) != os.path.normcase(os.path.realpath(expected)):
    raise SystemExit(f'Clúster inesperado: {actual}; se esperaba {expected}; no se modificó.')
cmd(base + ['-At', '-c', 'SELECT version()'])
files = [
    'sql/baseline/LawWare_v2_00_esquema.sql',
    'sql/baseline/LawWare_v2_01_integridad.sql',
    'sql/baseline/LawWare_v2_02_seguridad_rls.sql',
    'sql/migrations/v2.1/01_migracion_trazabilidad_auditoria_v2_1.sql',
    'sql/migrations/v2.2/01_migracion_modelo_logico_v2_2.sql',
]
for filename in files + ['tests/adversarial/02_pruebas_adversariales_trazabilidad_v2_2.sql', 'tests/integration/06_pruebas_roles_runtime.sql', 'tests/integration/07_validacion_modelo_logico_v2_2.sql', 'scripts/utilities/04_consultas_forenses.sql', 'tests/fixtures/concurrencia.sql', 'tests/fixtures/privacidad.sql', 'tests/audit/casos_independientes.py', 'tests/privacy/casos_independientes.py', 'tests/security/casos_independientes.py', 'tests/concurrency/08_pruebas_concurrencia.py', 'tests/safe_test_cluster.py', 'scripts/validation/07_comparar_catalogo.py', 'scripts/validation/08_comparar_restricciones.py', 'diagrams/modelo_dbdiagram_v2_2.dbml']:
    print('SHA256', hashlib.sha256((root / filename).read_bytes()).hexdigest(), filename, flush=True)

cmd(base + ['-c', "DO $$ BEGIN IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='lawware_migrador') THEN CREATE ROLE lawware_migrador LOGIN CREATEROLE NOSUPERUSER NOBYPASSRLS; END IF; IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='lawware_test_privacidad') THEN CREATE ROLE lawware_test_privacidad LOGIN NOSUPERUSER NOCREATEROLE NOCREATEDB NOBYPASSRLS; END IF; END $$;"])
db = 'lawware_test_' + uuid.uuid4().hex[:12]
cmd(base + ['-c', f'CREATE DATABASE {db} OWNER lawware_migrador'])
catalog_report = None
try:
    for filename in files:
        cmd(base + ['-f', filename], 'lawware_migrador', db)
    roles = 'lawware_app,lawware_auth_service,lawware_editor_service,lawware_grading_service,lawware_progress_service,lawware_privacy_service,lawware_admin_service,lawware_audit_writer,lawware_profile_service'
    cmd(base + ['-c', f'GRANT {roles} TO lawware_migrador WITH SET TRUE; GRANT lawware_privacy_service TO lawware_test_privacidad;'])
    cmd([sys.executable, 'scripts/validation/99_validacion_estatica.py'], 'lawware_migrador', db)
    for filename in ['tests/adversarial/02_pruebas_adversariales_trazabilidad_v2_2.sql',
                     'tests/integration/06_pruebas_roles_runtime.sql',
                     'tests/integration/07_validacion_modelo_logico_v2_2.sql',
                     'scripts/utilities/04_consultas_forenses.sql']:
        cmd(base + ['-f', filename], 'lawware_migrador', db)
    cmd([sys.executable, 'scripts/validation/07_comparar_catalogo.py'], 'lawware_migrador', db)
    catalog_report = cmd([sys.executable, 'scripts/validation/08_comparar_restricciones.py'], 'lawware_migrador', db)
    for suite in ['tests/audit/casos_independientes.py', 'tests/privacy/casos_independientes.py', 'tests/security/casos_independientes.py']:
        names = cmd([sys.executable, suite, '--list'], 'lawware_migrador', db).strip().splitlines()
        for name in names:
            cmd([sys.executable, suite, '--case', name], 'lawware_migrador', db)
        cmd([sys.executable, suite, '--reverse'], 'lawware_migrador', db)
    cmd([sys.executable, 'tests/concurrency/08_pruebas_concurrencia.py', '--case', 'vinculo'], 'lawware_migrador', db)
    rev_db = 'lawware_test_' + uuid.uuid4().hex[:12]
    cmd(base + ['-c', f'CREATE DATABASE {rev_db} OWNER lawware_migrador'])
    try:
        for filename in files:
            cmd(base + ['-f', filename], 'lawware_migrador', rev_db)
        cmd([sys.executable, 'tests/concurrency/08_pruebas_concurrencia.py', '--case', 'revocacion'], 'lawware_migrador', rev_db)
    finally:
        cmd(base + ['-c', f'DROP DATABASE {rev_db} WITH (FORCE)'])
    if catalog_report is not None:
        report_path = root / 'docs' / 'test-results' / 'comparacion_restricciones.json'
        with report_path.open('w', encoding='utf8', newline='\n') as report_file:
            report_file.write(catalog_report.rstrip() + '\n')
    print('OK: validación completa en', db, flush=True)
finally:
    cmd(base + ['-c', f'DROP DATABASE {db} WITH (FORCE)'])
