"""Validacion ESTATICA (no sustituye ejecutar PostgreSQL): LawWare v2 + v2.1 + v2.2."""
from __future__ import annotations
from pathlib import Path
import re, json

ROOT = Path(__file__).resolve().parents[2]
DBML = ROOT / 'diagrams' / 'modelo_dbdiagram_v2_2.dbml'
MIGRATION_V21 = ROOT / 'sql' / 'migrations' / 'v2.1' / '01_migracion_trazabilidad_auditoria_v2_1.sql'
MIGRATION_V22 = ROOT / 'sql' / 'migrations' / 'v2.2' / '01_migracion_modelo_logico_v2_2.sql'
BASE_SCHEMA = ROOT / 'sql' / 'baseline' / 'LawWare_v2_00_esquema.sql'
BASE_INTEGRITY = ROOT / 'sql' / 'baseline' / 'LawWare_v2_01_integridad.sql'
BASE_SECURITY = ROOT / 'sql' / 'baseline' / 'LawWare_v2_02_seguridad_rls.sql'

def tables_and_columns(raw):
    tables={}
    for m in re.finditer(r'(?m)^Table\s+(\w+)\s*\{',raw):
        name=m.group(1); j=m.end(); depth=1
        while depth and j<len(raw):
            depth += (raw[j]=='{')-(raw[j]=='}'); j+=1
        block=raw[m.end():j-1]
        body=re.sub(r'(?ms)^\s*indexes\s*\{.*?\n\s*\}', '', block)
        cols={}
        for line in body.splitlines():
            line=line.strip()
            if not line or line.startswith(('//','Note:', '#')): continue
            c=re.match(r'(\w+)\s+(uuid|varchar(?:\(\d+\))?|char(?:\(\d+\))?|text|smallint|integer|int|boolean|timestamptz|inet|jsonb|numeric(?:\([^)]*\))?)',line)
            if c: cols[c.group(1)]=c.group(2)
        tables[name]=cols
    return tables

raw=DBML.read_text(encoding='utf-8')
migration_v21=MIGRATION_V21.read_text(encoding='utf-8')
migration=MIGRATION_V22.read_text(encoding='utf-8')
base=BASE_SCHEMA.read_text(encoding='utf-8')
base_integrity=BASE_INTEGRITY.read_text(encoding='utf-8')
base_security=BASE_SECURITY.read_text(encoding='utf-8')
tables=tables_and_columns(raw)
refs=[]
for line in raw.splitlines():
    if not line.startswith('Ref: '): continue
    lhs,rhs=line[5:].split(' > ')
    def parse_side(side):
        match=re.fullmatch(r'(\w+)\.\(([^)]+)\)',side.strip())
        if match: return match.group(1),[s.strip() for s in match.group(2).split(',')]
        match=re.fullmatch(r'(\w+)\.(\w+)',side.strip())
        if match: return match.group(1),[match.group(2)]
        raise ValueError('Referencia DBML no reconocida: '+side)
    a=parse_side(lhs); b=parse_side(rhs)
    refs.append((a,b))
    if a[0] not in tables or b[0] not in tables:
        raise AssertionError(f'Referencia a tabla inexistente {a} / {b}')
    for col in a[1]:
        if col not in tables[a[0]]: raise AssertionError(f'Columna FK origen ausente: {a[0]}.{col}')
    for col in b[1]:
        if col not in tables[b[0]]: raise AssertionError(f'Columna FK destino ausente: {b[0]}.{col}')
    if len(a[1])!=len(b[1]): raise AssertionError('FK compuesta de distinta aridad')

checks={
 'modelo_38_tablas': len(tables)==38,
 'campos_286': sum(map(len,tables.values()))==286,
 'fks_dbml_69':len(refs)==69,
 'usuario_datos_requeridos': all(k in tables['usuario'] for k in ('nombres','apellidos','tipo_usuario','ultimo_acceso_exitoso_en')),
 'perfil_condicional_y_foto': all(k in tables['perfil_usuario'] for k in ('institucion_educativa','matricula','foto_perfil_ref')),
 'autor_y_audiencia_mundo': all(k in tables['modulo'] for k in ('creado_por','audiencia')),
 'seccion_con_caso_versionado': 'id_leccion_version' in tables['dilema_version'],
 'campos_personaje_caso': all(k in tables['dilema_version'] for k in ('frase_personaje','consejo_warry')),
 'consecuencia_con_titulo_y_texto': 'titulo' in tables['nodo_dilema'] and 'contenido' in tables['nodo_dilema'],
 'aceptaciones_legales_independientes': 'aceptacion_aviso_privacidad' in tables and 'aceptacion_terminos_condiciones' in tables,
 'version_y_fecha_aceptada': all('aceptado_en' in tables[t] for t in ('aceptacion_aviso_privacidad','aceptacion_terminos_condiciones')),
 'ultima_seccion_para_reanudar': 'id_ultima_leccion_version' in tables['avance_mundo'],
 'ledger_comun_de_progreso': all(k in tables['evento_aprendizaje'] for k in ('xp_otorgado','tipo_evento','id_insignia','id_modulo')),
 'origen_revocacion_fk':any(a[0]=='consentimiento' and a[1]==['id_evento_origen','id_aviso'] for a,b in refs),
 'actor_db_auditoria': 'rol_sesion_db' in tables['auditoria'] and 'session_user' in migration_v21,
 'token_hash_no_secreto': 'hash_token_vinculacion' in tables['aviso_presentacion'],
 'consentimiento_completo_deferido': 'DEFERRABLE INITIALLY DEFERRED' in migration_v21,
 'hash_evidencia_sha256': 'sha256(convert_to(' in migration_v21,
 'revocacion_relacionada': 'id_evento_origen' in tables['consentimiento'],
 'auditoria_nueva_cobertura': migration_v21.count('CREATE TRIGGER tr_auditoria_')>=16,
 'sin_insercion_directa_api_auditoria': 'GRANT INSERT ON lawware.auditoria TO lawware_audit_writer;' in base_security,
 'sin_update_auditoria': 'tr_auditoria_append_only' in base_integrity,
 'control_preflight_existentes': 'requiere una BD de desarrollo sin evidencia historica' in migration_v21
      and 'requiere una BD de desarrollo sin datos de negocio' in migration,
 'revocar_escritura_directa_consentimiento': 'REVOKE UPDATE(id_usuario)' in migration_v21,
 'consentimiento_tiene_sello_cierre': 'fn_sellar_evento_consentimiento' in migration_v21,
 'fuentes_de_logs_fallidos_separadas': 'fn_timestamp_auditoria' in migration_v21,
 'activacion_exige_perfil_y_dos_aceptaciones': 'ct_usuario_activo_modelo' in migration and 'aceptacion_terminos_condiciones' in migration,
 'ledger_inmutable_y_resumen_compartido': 'tr_evento_aprendizaje_append_only' in migration and 'v_progreso_usuario' in migration,
 'audiencia_aplicada_a_vistas': migration.count('fn_modulo_visible(m.id_modulo)') >= 7,
}
result={
 'resultado':'APROBADA_REVISION_ESTATICA' if all(checks.values()) else 'FALLO_REVISION_ESTATICA',
 'tablas':len(tables),
 'columnas_dbml':sum(map(len,tables.values())),
 'referencias_dbml':len(refs),
 'columnas_nuevas':sum(map(len,tables.values()))-208,
 'controles':checks,
 'limites':[
 'La revision estatica no sustituye pruebas de integridad, RLS o concurrencia.',
 'No se han probado roles reales, RLS, concurrencia ni restauracion en Render.',
 'Requiere BD vacia de evidencia; para bases pobladas hace falta migracion de datos.',
 'Los fallos y SELECT sensibles deben registrarse en el backend o en plataforma de logs.'
 ]
}
# Evidencia historica conservada; esta ejecucion escribe solo a stdout.
print(json.dumps(result,indent=2,ensure_ascii=False))
if not all(checks.values()): raise SystemExit(2)
