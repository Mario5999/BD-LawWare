"""Eventos semánticos y rollback, con una transacción por escenario."""
import shutil
from pathlib import Path
import argparse
import os
import subprocess
import sys

psql = os.environ.get('PSQL') or shutil.which('psql') or (r'C:\Program Files\PostgreSQL\17\bin\psql.exe' if os.name == 'nt' else 'psql')
fixture = r"""
BEGIN;
INSERT INTO lawware.usuario(id_usuario,auth0_id,nombres,apellidos,correo,tipo_usuario,estado)
VALUES('a0000000-0000-4000-8000-000000000001','auth0|audit-a','Actor','Ficticio','audit@example.invalid','MAESTRO','PENDIENTE_REGISTRO');
SELECT set_config('app.user_id','a0000000-0000-4000-8000-000000000001',true);
SELECT set_config('app.request_id','bb000000-0000-4000-8000-000000000001',true);
SELECT set_config('app.correlation_id','aa000000-0000-4000-8000-000000000001',true);
SELECT set_config('app.service','audit-test',true);
"""
cases = {
    'rbac_actor_correlacion': r"""
      SET LOCAL ROLE lawware_admin_service;
      INSERT INTO lawware.rol(id_rol,codigo,nombre,descripcion) VALUES('b0000000-0000-4000-8000-000000000001','T','rol ficticio','test');
      INSERT INTO lawware.permiso(id_permiso,codigo,nombre,descripcion) VALUES('b0000000-0000-4000-8000-000000000002','T','permiso ficticio','test');
      INSERT INTO lawware.rol_permiso(id_rol,id_permiso) VALUES('b0000000-0000-4000-8000-000000000001','b0000000-0000-4000-8000-000000000002');
      RESET ROLE;
      DO $$ BEGIN IF (SELECT count(*) FROM lawware.auditoria WHERE tipo_entidad IN ('rol','permiso','rol_permiso') AND id_usuario_actor='a0000000-0000-4000-8000-000000000001' AND id_correlacion='aa000000-0000-4000-8000-000000000001' AND id_peticion='bb000000-0000-4000-8000-000000000001' AND servicio_origen='audit-test')<>3 THEN RAISE EXCEPTION 'auditoria RBAC/actor'; END IF; END $$;""",
    'publicacion_retiro': r"""
      SET LOCAL ROLE lawware_editor_service;
      INSERT INTO lawware.modulo(id_modulo,titulo,descripcion,nivel,orden,creado_por,audiencia)
      VALUES('b0000000-0000-4000-8000-000000000003','Modulo ficticio','test','BASICO',1,'a0000000-0000-4000-8000-000000000001','PUBLICO_GENERAL');
      UPDATE lawware.modulo SET estado='PUBLICADO' WHERE id_modulo='b0000000-0000-4000-8000-000000000003';
      UPDATE lawware.modulo SET estado='INACTIVO' WHERE id_modulo='b0000000-0000-4000-8000-000000000003';
      RESET ROLE;
      DO $$ BEGIN IF (SELECT count(*) FROM lawware.auditoria WHERE id_objeto='b0000000-0000-4000-8000-000000000003' AND estado_nuevo IN ('PUBLICADO','INACTIVO'))<>2 THEN RAISE EXCEPTION 'publicacion o retiro sin auditoria'; END IF; END $$;""",
    'finalidad_actualizada': r"""
      SET LOCAL ROLE lawware_admin_service;
      INSERT INTO lawware.finalidad_tratamiento(id_finalidad,codigo,nombre,descripcion) VALUES('b0000000-0000-4000-8000-000000000004','T','finalidad ficticia','test');
      UPDATE lawware.finalidad_tratamiento SET nombre='finalidad editada' WHERE id_finalidad='b0000000-0000-4000-8000-000000000004';
      RESET ROLE;
      DO $$ BEGIN IF (SELECT count(*) FROM lawware.auditoria WHERE tipo_entidad='finalidad_tratamiento' AND id_objeto='b0000000-0000-4000-8000-000000000004')<>2 THEN RAISE EXCEPTION 'finalidad sin auditoria'; END IF; END $$;""",
    'fallo_revertido': r"""
      DO $$ DECLARE n int; BEGIN
       SELECT count(*) INTO n FROM lawware.auditoria;
       BEGIN INSERT INTO lawware.modulo(id_modulo,titulo,descripcion,nivel,orden,creado_por,audiencia)
        VALUES('b0000000-0000-4000-8000-000000000005','Temporal','test','BASICO',1,'a0000000-0000-4000-8000-000000000001','PUBLICO_GENERAL'); RAISE EXCEPTION 'rollback intencional';
       EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'rollback intencional' THEN RAISE; END IF; END;
       IF (SELECT count(*) FROM lawware.auditoria)<>n THEN RAISE EXCEPTION 'fallo quedo como exito'; END IF;
      END $$;""",
    'append_only': r"""
      DO $$ BEGIN BEGIN UPDATE lawware.auditoria SET resultado='FALLO'; RAISE EXCEPTION 'FAIL update';
       EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Evidencia historica%' THEN RAISE; END IF; END;
       BEGIN DELETE FROM lawware.auditoria; RAISE EXCEPTION 'FAIL delete';
       EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Evidencia historica%' THEN RAISE; END IF; END;
      END $$;""",
}
parser = argparse.ArgumentParser()
parser.add_argument('--case', choices=sorted(cases))
parser.add_argument('--reverse', action='store_true')
parser.add_argument('--list', action='store_true')
args = parser.parse_args()
if args.list:
    print('\n'.join(sorted(cases)))
    sys.exit(0)
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from safe_test_cluster import require_disposable_cluster
require_disposable_cluster(psql)
names = [args.case] if args.case else sorted(cases, reverse=args.reverse)
for name in names:
    result = subprocess.run([psql, '-X', '-q', '-v', 'ON_ERROR_STOP=1'],
                            input=fixture + cases[name] + '\nROLLBACK;\n', text=True,
                            encoding='utf8', capture_output=True)
    if result.returncode:
        print(f'FAIL auditoria {name}\n{result.stdout}\n{result.stderr}', file=sys.stderr)
        sys.exit(result.returncode)
    print('OK auditoria independiente:', name, flush=True)
