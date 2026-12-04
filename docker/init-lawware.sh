#!/bin/sh
set -eu

MIGRADOR_PASSWORD="${LAWWARE_MIGRADOR_PASSWORD:-lawware_migrador_dev}"
RUNTIME_USER="${LAWWARE_RUNTIME_USER:-lawware_runtime}"
RUNTIME_PASSWORD="${LAWWARE_RUNTIME_PASSWORD:-lawware_runtime_dev}"
TARGET_DB="${POSTGRES_DB:-lawware}"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
  -v migrador_pass="$MIGRADOR_PASSWORD" \
  -v target_db="$TARGET_DB" <<'EOSQL'
SELECT format(
  'CREATE ROLE lawware_migrador LOGIN CREATEROLE NOSUPERUSER NOBYPASSRLS PASSWORD %L',
  :'migrador_pass'
)
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lawware_migrador')\gexec

SELECT format('ALTER DATABASE %I OWNER TO lawware_migrador', :'target_db')\gexec
EOSQL

for sql_file in \
  /opt/lawware/sql/baseline/LawWare_v2_00_esquema.sql \
  /opt/lawware/sql/baseline/LawWare_v2_01_integridad.sql \
  /opt/lawware/sql/baseline/LawWare_v2_02_seguridad_rls.sql \
  /opt/lawware/sql/migrations/v2.1/01_migracion_trazabilidad_auditoria_v2_1.sql \
  /opt/lawware/sql/migrations/v2.2/01_migracion_modelo_logico_v2_2.sql \
  /opt/lawware/sql/migrations/v2.3/01_migracion_autenticacion_local.sql
do
  echo "Aplicando $sql_file como lawware_migrador en $TARGET_DB..."
  psql -X -q -v ON_ERROR_STOP=1 --username lawware_migrador --dbname "$TARGET_DB" -f "$sql_file"
done

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$TARGET_DB" \
  -v runtime_user="$RUNTIME_USER" \
  -v runtime_pass="$RUNTIME_PASSWORD" <<'EOSQL'
SELECT format(
  'CREATE ROLE %I LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD %L',
  :'runtime_user',
  :'runtime_pass'
)
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'runtime_user')\gexec

SELECT format('GRANT lawware_app TO %I WITH INHERIT TRUE, SET TRUE', :'runtime_user')\gexec

SELECT format(
  'GRANT lawware_auth_service, lawware_editor_service, lawware_grading_service, lawware_progress_service, lawware_privacy_service, lawware_admin_service, lawware_audit_writer, lawware_profile_service TO %I WITH INHERIT FALSE, SET TRUE',
  :'runtime_user'
)\gexec

SELECT format('ALTER ROLE %I SET search_path = lawware, pg_catalog', :'runtime_user')\gexec
EOSQL
