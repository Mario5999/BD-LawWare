"""Privacidad: cada caso crea su propio fixture y revierte su transacción."""
import shutil
import argparse
import os
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[2]
psql = os.environ.get('PSQL') or shutil.which('psql') or (r'C:\Program Files\PostgreSQL\17\bin\psql.exe' if os.name == 'nt' else 'psql')
fixture = (root / 'tests/fixtures/privacidad.sql').read_text(encoding='utf8')
identity = "SELECT set_config('app.user_id','90000000-0000-4000-8000-000000000001',true);\n"
link = "SELECT lawware.fn_vincular_prerregistro('93000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_O_MAS');\n"
revocation = r"""
 INSERT INTO lawware.consentimiento(id_consentimiento,id_presentacion,id_aviso,id_usuario,tipo_evento,id_evento_origen,mecanismo)
 VALUES('94000000-0000-4000-8000-000000000011','93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','REVOCACION','94000000-0000-4000-8000-000000000001','PANEL_PRIVACIDAD');
 INSERT INTO lawware.consentimiento_finalidad(id_consentimiento,id_aviso,id_finalidad,autorizado)
 VALUES('94000000-0000-4000-8000-000000000011','91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001',false);
 SELECT lawware.fn_sellar_evento_consentimiento('94000000-0000-4000-8000-000000000011',NULL);
"""
cases = {
    'aviso_inexistente': r"""
      DO $$ BEGIN BEGIN
        INSERT INTO lawware.aviso_presentacion(id_aviso,id_sesion_registro,direccion_ip,canal,hash_token_vinculacion)
        VALUES ('91000000-0000-4000-8000-000000000099',gen_random_uuid(),'192.0.2.13','WEB',repeat('a',64));
        RAISE EXCEPTION 'FAIL aviso inexistente';
      EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Solo puede presentarse aviso vigente%' THEN RAISE; END IF; END; END $$;""",
    'token_incorrecto': identity + r"""
      DO $$ BEGIN BEGIN
        PERFORM lawware.fn_vincular_prerregistro('93000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','TOKEN_INCORRECTO_DE_LONGITUD_SUFICIENTE');
        RAISE EXCEPTION 'FAIL token';
      EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Prerregistro inexistente%' THEN RAISE; END IF; END; END $$;""",
    'vinculo_otro_titular': identity + r"""
      DO $$ BEGIN BEGIN
        PERFORM lawware.fn_vincular_prerregistro('93000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000002','SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_O_MAS');
        RAISE EXCEPTION 'FAIL titular';
      EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'La identidad Auth0 validada%' THEN RAISE; END IF; END; END $$;""",
    'vinculo_valido': identity + link + r"""
      DO $$ BEGIN IF NOT EXISTS(SELECT FROM lawware.consentimiento WHERE id_consentimiento='94000000-0000-4000-8000-000000000001' AND id_usuario='90000000-0000-4000-8000-000000000001') THEN RAISE EXCEPTION 'vinculo ausente'; END IF; END $$;
      SET CONSTRAINTS ALL IMMEDIATE;""",
    'sello_incompleto_y_finalidad_ajena': identity + r"""
      INSERT INTO lawware.aviso_presentacion(id_presentacion,id_aviso,id_sesion_registro,direccion_ip,canal,hash_token_vinculacion)
      VALUES ('93000000-0000-4000-8000-000000000088','91000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000087','192.0.2.12','WEB',encode(sha256(convert_to('SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_OTRO','UTF8')),'hex'));
      INSERT INTO lawware.consentimiento(id_consentimiento,id_presentacion,id_aviso,tipo_evento,mecanismo)
      VALUES ('94000000-0000-4000-8000-000000000088','93000000-0000-4000-8000-000000000088','91000000-0000-4000-8000-000000000001','DECISION','CASILLA_EXPLICITA');
      DO $$ BEGIN
       BEGIN INSERT INTO lawware.consentimiento_finalidad(id_consentimiento,id_aviso,id_finalidad,autorizado)
        VALUES ('94000000-0000-4000-8000-000000000088','91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000003',true);
        RAISE EXCEPTION 'FAIL finalidad ajena';
       EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Finalidad inexistente en aviso%' THEN RAISE; END IF; END;
       BEGIN PERFORM lawware.fn_sellar_evento_consentimiento('94000000-0000-4000-8000-000000000088','SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_OTRO'); RAISE EXCEPTION 'FAIL sello incompleto';
       EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Evento incompleto%' THEN RAISE; END IF; END;
      END $$;""",
    'decision_parcial_no_sella': identity + r"""
      INSERT INTO lawware.aviso_presentacion(id_presentacion,id_aviso,id_sesion_registro,direccion_ip,canal,hash_token_vinculacion)
      VALUES ('93000000-0000-4000-8000-000000000088','91000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000087','192.0.2.12','WEB',encode(sha256(convert_to('SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_OTRO','UTF8')),'hex'));
      INSERT INTO lawware.consentimiento(id_consentimiento,id_presentacion,id_aviso,tipo_evento,mecanismo)
      VALUES ('94000000-0000-4000-8000-000000000088','93000000-0000-4000-8000-000000000088','91000000-0000-4000-8000-000000000001','DECISION','CASILLA_EXPLICITA');
      INSERT INTO lawware.consentimiento_finalidad(id_consentimiento,id_aviso,id_finalidad,autorizado)
      VALUES ('94000000-0000-4000-8000-000000000088','91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001',true);
      DO $$ BEGIN BEGIN PERFORM lawware.fn_sellar_evento_consentimiento('94000000-0000-4000-8000-000000000088','SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_OTRO'); RAISE EXCEPTION 'FAIL decision parcial';
      EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Decision incompleta%' THEN RAISE; END IF; END; END $$;""",
    'revocacion_parcial': identity + link + revocation + r"""
      DO $$ BEGIN IF NOT EXISTS(SELECT FROM lawware.consentimiento c JOIN lawware.consentimiento_finalidad f USING(id_consentimiento)
        WHERE c.id_consentimiento='94000000-0000-4000-8000-000000000011' AND c.id_evento_origen='94000000-0000-4000-8000-000000000001' AND f.autorizado=false AND c.hash_evidencia IS NOT NULL)
        THEN RAISE EXCEPTION 'revocacion incompleta'; END IF; END $$;
      SET CONSTRAINTS ALL IMMEDIATE;""",
    'revocacion_duplicada': identity + link + revocation + r"""
      DO $$ BEGIN BEGIN
       INSERT INTO lawware.consentimiento(id_consentimiento,id_presentacion,id_aviso,id_usuario,tipo_evento,id_evento_origen,mecanismo)
       VALUES('94000000-0000-4000-8000-000000000012','93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','REVOCACION','94000000-0000-4000-8000-000000000001','PANEL_PRIVACIDAD');
       INSERT INTO lawware.consentimiento_finalidad(id_consentimiento,id_aviso,id_finalidad,autorizado)
       VALUES('94000000-0000-4000-8000-000000000012','91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001',false);
       RAISE EXCEPTION 'FAIL duplicado';
      EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'La finalidad ya fue revocada%' THEN RAISE; END IF; END; END $$;""",
    'revocacion_doble_sin_sello': identity + link + r"""
      DO $$ BEGIN BEGIN
       INSERT INTO lawware.consentimiento(id_consentimiento,id_presentacion,id_aviso,id_usuario,tipo_evento,id_evento_origen,mecanismo) VALUES
       ('94000000-0000-4000-8000-000000000021','93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','REVOCACION','94000000-0000-4000-8000-000000000001','PANEL_PRIVACIDAD'),
       ('94000000-0000-4000-8000-000000000022','93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','REVOCACION','94000000-0000-4000-8000-000000000001','PANEL_PRIVACIDAD');
       INSERT INTO lawware.consentimiento_finalidad(id_consentimiento,id_aviso,id_finalidad,autorizado) VALUES
       ('94000000-0000-4000-8000-000000000021','91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001',false),
       ('94000000-0000-4000-8000-000000000022','91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001',false);
       RAISE EXCEPTION 'FAIL doble revocacion sin sello';
      EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'La finalidad ya fue revocada%' THEN RAISE; END IF; END; END $$;""",
    'historial_inmutable': r"""
      RESET ROLE;
      DO $$ BEGIN BEGIN UPDATE lawware.consentimiento SET hash_evidencia=repeat('a',64) WHERE id_consentimiento='94000000-0000-4000-8000-000000000001'; RAISE EXCEPTION 'FAIL historial';
      EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Evento de consentimiento inmutable%' THEN RAISE; END IF; END; END $$;""",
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
                            input=fixture + cases[name] + '\nROLLBACK;\n',
                            text=True, encoding='utf8', capture_output=True)
    if result.returncode:
        print(f'FAIL privacidad {name}\n{result.stdout}\n{result.stderr}', file=sys.stderr)
        sys.exit(result.returncode)
    print('OK privacidad independiente:', name, flush=True)
