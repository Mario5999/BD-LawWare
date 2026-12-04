"""Casos aislados: cada invocación crea fixtures y revierte su transacción."""
import shutil
from pathlib import Path
import argparse
import os
import subprocess
import sys

PSQL = os.environ.get('PSQL') or shutil.which('psql') or (r'C:\Program Files\PostgreSQL\17\bin\psql.exe' if os.name == 'nt' else 'psql')
FIXTURE = r"""
BEGIN;
INSERT INTO lawware.usuario(id_usuario,auth0_id,nombres,apellidos,correo,tipo_usuario,estado) VALUES
('a0000000-0000-4000-8000-000000000001','auth0|fixture-a','A','Ficticio','a@example.invalid','PUBLICO_GENERAL','PENDIENTE_REGISTRO'),
('a0000000-0000-4000-8000-000000000002','auth0|fixture-b','B','Ficticio','b@example.invalid','PUBLICO_GENERAL','PENDIENTE_REGISTRO');
INSERT INTO lawware.solicitud_privacidad(id_usuario,tipo,descripcion) VALUES
('a0000000-0000-4000-8000-000000000001','ACCESO','ficticia A'),
('a0000000-0000-4000-8000-000000000002','ACCESO','ficticia B');
"""
A = 'a0000000-0000-4000-8000-000000000001'
B = 'a0000000-0000-4000-8000-000000000002'


def context(user):
    return f"SELECT set_config('app.user_id','{user}',true);\n"


CASES = {
    'app_sin_identidad': r"""
      SET LOCAL ROLE lawware_app;
      DO $$ BEGIN
        IF (SELECT count(*) FROM lawware.usuario)<>0 OR (SELECT count(*) FROM lawware.solicitud_privacidad)<>0 THEN RAISE EXCEPTION 'sin identidad devuelve filas'; END IF;
        BEGIN INSERT INTO lawware.solicitud_privacidad(id_usuario,tipo) VALUES ('a0000000-0000-4000-8000-000000000001','ACCESO'); RAISE EXCEPTION 'insercion sin identidad'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
      END $$;""",
    'app_identidad_a': context(A) + r"""
      SET LOCAL ROLE lawware_app;
      DO $$ BEGIN
        IF (SELECT count(*) FROM lawware.usuario)<>1 OR (SELECT count(*) FROM lawware.solicitud_privacidad)<>1 OR EXISTS(SELECT FROM lawware.usuario WHERE id_usuario='a0000000-0000-4000-8000-000000000002') THEN RAISE EXCEPTION 'RLS A'; END IF;
        BEGIN INSERT INTO lawware.solicitud_privacidad(id_usuario,tipo) VALUES ('a0000000-0000-4000-8000-000000000002','ACCESO'); RAISE EXCEPTION 'solicitud ajena'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
        BEGIN PERFORM * FROM lawware.rol; RAISE EXCEPTION 'lectura rol'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
      END $$;""",
    'app_identidad_b': context(B) + r"""
      SET LOCAL ROLE lawware_app;
      DO $$ BEGIN IF (SELECT count(*) FROM lawware.usuario)<>1 OR EXISTS(SELECT FROM lawware.usuario WHERE id_usuario='a0000000-0000-4000-8000-000000000001') OR (SELECT count(*) FROM lawware.solicitud_privacidad)<>1 THEN RAISE EXCEPTION 'RLS B'; END IF; END $$;""",
    'contexto_manipulable': context(A) + r"""
      SET LOCAL ROLE lawware_app;
      SELECT set_config('app.user_id','a0000000-0000-4000-8000-000000000002',true);
      DO $$ BEGIN IF NOT EXISTS(SELECT FROM lawware.usuario WHERE id_usuario='a0000000-0000-4000-8000-000000000002') THEN RAISE EXCEPTION 'se esperaba demostrar suplantacion de GUC'; END IF; END $$;
      SELECT set_config('app.user_id','uuid-invalido',true);
      DO $$ BEGIN BEGIN PERFORM * FROM lawware.usuario; RAISE EXCEPTION 'contexto invalido aceptado'; EXCEPTION WHEN invalid_text_representation THEN NULL; END; END $$;""",
    'limpieza_contexto_transaccional': context(A) + r"""
      SET LOCAL ROLE lawware_app;
      DO $$ BEGIN IF (SELECT count(*) FROM lawware.usuario)<>1 THEN RAISE EXCEPTION 'contexto inicial ausente'; END IF; END $$;
      ROLLBACK;
      BEGIN;
      SET LOCAL ROLE lawware_app;
      DO $$ BEGIN IF nullif(current_setting('app.user_id',true),'') IS NOT NULL OR (SELECT count(*) FROM lawware.usuario)<>0 THEN RAISE EXCEPTION 'contexto persiste tras rollback'; END IF; END $$;""",
    'auth_service': r"""
      SET LOCAL ROLE lawware_auth_service;
      INSERT INTO lawware.usuario(auth0_id,nombres,apellidos,correo,tipo_usuario,estado)
      VALUES ('auth0|fixture-c','C','Ficticio','c@example.invalid','PUBLICO_GENERAL','PENDIENTE_REGISTRO');
      DO $$ BEGIN IF (SELECT count(*) FROM lawware.usuario)<>3 THEN RAISE EXCEPTION 'auth no lee usuarios'; END IF;
        BEGIN PERFORM * FROM lawware.rol; RAISE EXCEPTION 'auth lee roles'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
      END $$;""",
    'editor_service': context(A) + r"""
      SET LOCAL ROLE lawware_editor_service;
      INSERT INTO lawware.modulo(titulo,descripcion,nivel,orden,creado_por,audiencia)
      VALUES ('Modulo ficticio','prueba','BASICO',1,'a0000000-0000-4000-8000-000000000001','PUBLICO_GENERAL');
      DO $$ BEGIN IF (SELECT count(*) FROM lawware.modulo)<>1 THEN RAISE EXCEPTION 'editor no lee modulo'; END IF;
        BEGIN INSERT INTO lawware.rol(codigo,nombre,descripcion) VALUES ('X','X','X'); RAISE EXCEPTION 'editor administra roles'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
      END $$;""",
    'admin_service': context(A) + r"""
      SET LOCAL ROLE lawware_admin_service;
      INSERT INTO lawware.rol(codigo,nombre,descripcion) VALUES ('X','rol ficticio','X');
      DO $$ BEGIN IF (SELECT count(*) FROM lawware.rol)<>1 THEN RAISE EXCEPTION 'admin no lee roles'; END IF;
        BEGIN INSERT INTO lawware.modulo(titulo,descripcion,nivel,orden) VALUES ('X','X','BASICO',1); RAISE EXCEPTION 'admin edita contenido'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
      END $$;""",
    'grading_service': context(A) + r"""
      SET LOCAL ROLE lawware_grading_service;
      DO $$ BEGIN PERFORM * FROM lawware.pregunta; PERFORM * FROM lawware.intento_evaluacion;
        BEGIN PERFORM * FROM lawware.auditoria; RAISE EXCEPTION 'grader lee auditoria'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
      END $$;""",
    'progress_service': context(A) + r"""
      SET LOCAL ROLE lawware_progress_service;
      DO $$ BEGIN PERFORM * FROM lawware.avance_leccion; PERFORM * FROM lawware.sesion_dilema;
        BEGIN PERFORM * FROM lawware.pregunta; RAISE EXCEPTION 'progreso lee respuestas'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
      END $$;""",
    'progress_rls_escritura': context(A) + r"""
      INSERT INTO lawware.modulo(id_modulo,titulo,descripcion,nivel,orden,creado_por,audiencia)
      VALUES('b0000000-0000-4000-8000-000000000010','M','ficticio','BASICO',1,'a0000000-0000-4000-8000-000000000001','PUBLICO_GENERAL');
      INSERT INTO lawware.leccion(id_leccion,id_modulo,orden,creado_por) VALUES('b0000000-0000-4000-8000-000000000011','b0000000-0000-4000-8000-000000000010',1,'a0000000-0000-4000-8000-000000000001');
      INSERT INTO lawware.leccion_version(id_leccion_version,id_leccion,numero_version,titulo,introduccion,idea_clave,subtitulo,explicacion,creado_por)
      VALUES('b0000000-0000-4000-8000-000000000012','b0000000-0000-4000-8000-000000000011',1,'L','Introduccion ficticia','Idea ficticia','Subtitulo','Explicacion ficticia','a0000000-0000-4000-8000-000000000001');
      UPDATE lawware.leccion_version SET estado='PUBLICADA',fecha_publicacion=clock_timestamp() WHERE id_leccion_version='b0000000-0000-4000-8000-000000000012';
      INSERT INTO lawware.avance_leccion(id_usuario,id_leccion_version,estado) VALUES('a0000000-0000-4000-8000-000000000002','b0000000-0000-4000-8000-000000000012','EN_PROGRESO');
      SET LOCAL ROLE lawware_progress_service;
      INSERT INTO lawware.avance_leccion(id_usuario,id_leccion_version,estado) VALUES('a0000000-0000-4000-8000-000000000001','b0000000-0000-4000-8000-000000000012','EN_PROGRESO');
      DO $$ DECLARE n int; BEGIN IF (SELECT count(*) FROM lawware.avance_leccion)<>1 THEN RAISE EXCEPTION 'progreso ve filas ajenas'; END IF;
        UPDATE lawware.avance_leccion SET estado='COMPLETADA' WHERE id_usuario='a0000000-0000-4000-8000-000000000002'; GET DIAGNOSTICS n=ROW_COUNT;
        IF n<>0 THEN RAISE EXCEPTION 'progreso modifica fila ajena'; END IF;
      END $$;""",
    'grading_rls_escritura': context(A) + r"""
      INSERT INTO lawware.modulo(id_modulo,titulo,descripcion,nivel,orden,creado_por,audiencia)
      VALUES('b0000000-0000-4000-8000-000000000020','M','ficticio','BASICO',1,'a0000000-0000-4000-8000-000000000001','PUBLICO_GENERAL');
      INSERT INTO lawware.evaluacion(id_evaluacion,id_modulo,creado_por) VALUES('b0000000-0000-4000-8000-000000000021','b0000000-0000-4000-8000-000000000020','a0000000-0000-4000-8000-000000000001');
      INSERT INTO lawware.evaluacion_version(id_evaluacion_version,id_evaluacion,numero_version,titulo,creado_por) VALUES('b0000000-0000-4000-8000-000000000022','b0000000-0000-4000-8000-000000000021',1,'E','a0000000-0000-4000-8000-000000000001');
      INSERT INTO lawware.pregunta(id_evaluacion_version,texto,tipo_pregunta,puntaje,orden,respuesta_esperada) VALUES('b0000000-0000-4000-8000-000000000022','Q','COMPLETAR',1,1,'respuesta ficticia');
      UPDATE lawware.evaluacion_version SET estado='PUBLICADA',fecha_publicacion=clock_timestamp() WHERE id_evaluacion_version='b0000000-0000-4000-8000-000000000022';
      INSERT INTO lawware.intento_evaluacion(id_usuario,id_evaluacion_version) VALUES('a0000000-0000-4000-8000-000000000002','b0000000-0000-4000-8000-000000000022');
      SET LOCAL ROLE lawware_grading_service;
      INSERT INTO lawware.intento_evaluacion(id_usuario,id_evaluacion_version) VALUES('a0000000-0000-4000-8000-000000000001','b0000000-0000-4000-8000-000000000022');
      DO $$ DECLARE n int; BEGIN IF (SELECT count(*) FROM lawware.intento_evaluacion)<>1 THEN RAISE EXCEPTION 'calificador ve intentos ajenos'; END IF;
        UPDATE lawware.intento_evaluacion SET estado='CANCELADO' WHERE id_usuario='a0000000-0000-4000-8000-000000000002'; GET DIAGNOSTICS n=ROW_COUNT;
        IF n<>0 THEN RAISE EXCEPTION 'calificador modifica intento ajeno'; END IF;
      END $$;""",
    'privacy_service': context(A) + r"""
      SET LOCAL ROLE lawware_privacy_service;
      DO $$ BEGIN PERFORM * FROM lawware.aviso_privacidad; PERFORM * FROM lawware.solicitud_privacidad;
        BEGIN UPDATE lawware.auditoria SET resultado='FALLO'; RAISE EXCEPTION 'privacy modifica auditoria'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
      END $$;""",
    'audit_writer_sin_escritura': r"""
      SET LOCAL ROLE lawware_audit_writer;
      DO $$ BEGIN
        BEGIN INSERT INTO lawware.auditoria(accion,tipo_entidad,resultado) VALUES ('X','X','EXITO'); RAISE EXCEPTION 'writer fabrica auditoria'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
        BEGIN DELETE FROM lawware.auditoria; RAISE EXCEPTION 'writer borra auditoria'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
      END $$;""",
    'separacion_roles': r"""
      DO $$ DECLARE n int; BEGIN
        SELECT count(*) INTO n FROM pg_roles WHERE rolname=ANY(ARRAY['lawware_app','lawware_auth_service','lawware_editor_service','lawware_grading_service','lawware_progress_service','lawware_privacy_service','lawware_admin_service','lawware_audit_writer']) AND (rolsuper OR rolcreatedb OR rolcreaterole OR rolbypassrls OR rolcanlogin);
        IF n<>0 OR EXISTS(SELECT FROM pg_tables WHERE schemaname='lawware' AND tableowner=ANY(ARRAY['lawware_app','lawware_auth_service','lawware_editor_service','lawware_grading_service','lawware_progress_service','lawware_privacy_service','lawware_admin_service','lawware_audit_writer'])) THEN RAISE EXCEPTION 'privilegio owner o migrador'; END IF;
      END $$;""",
}

parser = argparse.ArgumentParser()
parser.add_argument('--case', choices=sorted(CASES))
parser.add_argument('--reverse', action='store_true')
parser.add_argument('--list', action='store_true')
args = parser.parse_args()
if args.list:
    print('\n'.join(sorted(CASES)))
    sys.exit(0)
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from safe_test_cluster import require_disposable_cluster
require_disposable_cluster(PSQL)
names = [args.case] if args.case else sorted(CASES, reverse=args.reverse)
for name in names:
    sql = FIXTURE + CASES[name] + '\nROLLBACK;\n'
    result = subprocess.run([PSQL, '-X', '-q', '-v', 'ON_ERROR_STOP=1'], input=sql,
                            text=True, encoding='utf8', capture_output=True)
    if result.returncode:
        print(f'FAIL {name}\n{result.stdout}\n{result.stderr}', file=sys.stderr)
        sys.exit(result.returncode)
    print('OK independiente:', name, flush=True)
