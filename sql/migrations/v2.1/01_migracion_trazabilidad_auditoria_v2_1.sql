-- LawWare v2.1: Trazabilidad verificable y auditoria por eventos.
-- Requiere LawWare v2.0 (00_esquema, 01_integridad, 02_seguridad_rls).
-- Solo para base de DESARROLLO SIN EVENTOS de privacidad ni auditoria.
-- Para datos existentes: preparar una migracion de backfill y conciliacion aparte.
-- Ejecutar COMO OWNER/MIGRADOR confiable. No es un script para la API.
BEGIN;
SET LOCAL search_path = lawware, pg_catalog, pg_temp;

DO $preflight$
BEGIN
 IF EXISTS (SELECT 1 FROM lawware.aviso_presentacion)
 OR EXISTS (SELECT 1 FROM lawware.consentimiento)
 OR EXISTS (SELECT 1 FROM lawware.consentimiento_finalidad)
 OR EXISTS (SELECT 1 FROM lawware.auditoria) THEN
   RAISE EXCEPTION 'v2.1 requiere una BD de desarrollo sin evidencia historica. No ejecutar sobre datos persistentes sin backfill.';
 END IF;
 IF EXISTS (
   SELECT 1 FROM lawware.aviso_privacidad
   WHERE lower(btrim(hash_contenido)) IS DISTINCT FROM
     encode(sha256(convert_to(contenido, 'UTF8')), 'hex')
 ) THEN
   RAISE EXCEPTION 'Hay avisos con hash_contenido distinto de SHA-256(contenido); corregir el origen antes de instalar v2.1';
 END IF;
END $preflight$;

-- 1. Nuevos campos sin crear tablas: el conteo permanece en 31.
ALTER TABLE lawware.aviso_presentacion
 ADD COLUMN id_correlacion uuid NOT NULL DEFAULT gen_random_uuid(),
 ADD COLUMN hash_token_vinculacion char(64) NOT NULL
   CHECK (hash_token_vinculacion ~ '^[0-9a-fA-F]{64}$');

ALTER TABLE lawware.consentimiento
 ADD COLUMN id_evento_origen uuid,
 ADD COLUMN mecanismo varchar(30) NOT NULL,
 ADD COLUMN id_correlacion uuid,
 ADD CONSTRAINT fk_consentimiento_evento_origen
   FOREIGN KEY (id_evento_origen, id_aviso)
   REFERENCES lawware.consentimiento(id_consentimiento, id_aviso)
   ON DELETE RESTRICT,
 ADD CONSTRAINT ck_consentimiento_mecanismo_origen CHECK (
   (tipo_evento='DECISION' AND id_evento_origen IS NULL AND
     mecanismo IN ('CASILLA_EXPLICITA','SELECCION_CONFIGURACION'))
   OR
   (tipo_evento='REVOCACION' AND id_evento_origen IS NOT NULL AND
     mecanismo IN ('PANEL_PRIVACIDAD','SOLICITUD_AUTENTICADA'))
 );

ALTER TABLE lawware.consentimiento
 ALTER COLUMN id_correlacion SET NOT NULL;
-- Para una BD limpia, la columna debe ser proporcionada por el trigger de insercion.
-- Se define DEFAULT para permitir la instruccion INSERT sin especificarla;
-- el trigger reemplaza SIEMPRE este valor por el de la presentacion vinculada.
ALTER TABLE lawware.consentimiento
 ALTER COLUMN id_correlacion SET DEFAULT gen_random_uuid();

ALTER TABLE lawware.auditoria
 ADD COLUMN id_correlacion uuid,
 ADD COLUMN id_peticion uuid,
 ADD COLUMN tipo_actor varchar(12) NOT NULL DEFAULT 'SERVICIO',
 ADD COLUMN servicio_origen varchar(80) NOT NULL DEFAULT 'postgresql',
 ADD COLUMN rol_sesion_db varchar(80) NOT NULL DEFAULT session_user,
 ADD COLUMN id_usuario_afectado uuid REFERENCES lawware.usuario(id_usuario) ON DELETE SET NULL,
 ADD COLUMN estado_anterior varchar(80),
 ADD COLUMN estado_nuevo varchar(80),
 ADD COLUMN codigo_error varchar(40),
 ADD COLUMN version_esquema_evento smallint NOT NULL DEFAULT 1,
 ADD CONSTRAINT ck_auditoria_tipo_actor CHECK (tipo_actor IN ('USUARIO','SERVICIO','SISTEMA')),
 ADD CONSTRAINT ck_auditoria_contexto_acotado CHECK (
   datos_contexto IS NULL OR
   (jsonb_typeof(datos_contexto)='object' AND octet_length(datos_contexto::text) <= 4096)
 );

CREATE INDEX ix_auditoria_correlacion_fecha
 ON lawware.auditoria(id_correlacion,fecha_evento DESC)
 WHERE id_correlacion IS NOT NULL;
CREATE INDEX ix_auditoria_usuario_afectado_fecha
 ON lawware.auditoria(id_usuario_afectado,fecha_evento DESC)
 WHERE id_usuario_afectado IS NOT NULL;
CREATE INDEX ix_consentimiento_evento_origen
 ON lawware.consentimiento(id_evento_origen)
 WHERE id_evento_origen IS NOT NULL;
-- Una decision por presentacion; para un nuevo consentimiento, mostrar aviso otra vez.
CREATE UNIQUE INDEX uq_consentimiento_decision_por_presentacion
 ON lawware.consentimiento(id_presentacion)
 WHERE tipo_evento='DECISION';
CREATE INDEX ix_presentacion_correlacion
 ON lawware.aviso_presentacion(id_correlacion);
CREATE UNIQUE INDEX uq_presentacion_token_hash
 ON lawware.aviso_presentacion(hash_token_vinculacion);

-- 2. Hash del aviso calculado sobre el texto, no solo 64 caracteres plausibles.
CREATE FUNCTION lawware.fn_verificar_hash_aviso()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $fn$
BEGIN
 IF lower(btrim(NEW.hash_contenido)) IS DISTINCT FROM
    encode(sha256(convert_to(NEW.contenido,'UTF8')),'hex') THEN
    RAISE EXCEPTION 'hash_contenido no coincide con SHA-256(contenido)';
 END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER tr_verificar_hash_aviso
BEFORE INSERT OR UPDATE OF contenido,hash_contenido ON lawware.aviso_privacidad
FOR EACH ROW EXECUTE FUNCTION lawware.fn_verificar_hash_aviso();

-- Token aleatorio generado por el BACKEND (32 bytes seguros, base64url).
-- Solo se conserva SHA-256(token), nunca el secreto de vinculacion.
CREATE OR REPLACE FUNCTION lawware.fn_aviso_presentable()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,lawware,pg_temp AS $fn$
DECLARE v_estado text;
BEGIN
 SELECT estado INTO v_estado FROM lawware.aviso_privacidad
 WHERE id_aviso=NEW.id_aviso FOR SHARE;
 IF v_estado IS DISTINCT FROM 'VIGENTE' THEN
    RAISE EXCEPTION 'Solo puede presentarse aviso vigente';
 END IF;
 IF NEW.direccion_ip IS NULL OR NEW.fecha_redaccion_ip IS NOT NULL THEN
   RAISE EXCEPTION 'La IP solo se minimiza despues del registro';
 END IF;
 IF NEW.id_usuario IS NOT NULL AND NEW.id_usuario IS DISTINCT FROM lawware.fn_app_user_id() THEN
   RAISE EXCEPTION 'La presentacion autenticada requiere el titular del contexto';
 END IF;
 IF NEW.hash_token_vinculacion IS NULL THEN
   RAISE EXCEPTION 'Falta hash del token seguro del prerregistro';
 END IF;
 NEW.fecha_presentacion:=clock_timestamp();
 RETURN NEW;
END $fn$;

-- 3. Integridad de consentimiento: origen y cronologia.
CREATE OR REPLACE FUNCTION lawware.fn_consentimiento_posterior()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,lawware,pg_temp AS $fn$
DECLARE
 v_presentacion lawware.aviso_presentacion%ROWTYPE;
 v_origen lawware.consentimiento%ROWTYPE;
BEGIN
 NEW.fecha_evento:=clock_timestamp();
 SELECT * INTO v_presentacion
 FROM lawware.aviso_presentacion
 WHERE id_presentacion=NEW.id_presentacion AND id_aviso=NEW.id_aviso
 FOR SHARE;
 IF NOT FOUND OR NEW.fecha_evento < v_presentacion.fecha_presentacion THEN
   RAISE EXCEPTION 'Evento de privacidad sin presentacion valida anterior';
 END IF;
 IF NEW.id_usuario IS NOT NULL AND NEW.id_usuario IS DISTINCT FROM lawware.fn_app_user_id() THEN
   RAISE EXCEPTION 'El evento requiere el titular del contexto';
 END IF;
 IF NEW.id_usuario IS DISTINCT FROM v_presentacion.id_usuario THEN
   RAISE EXCEPTION 'Titular del evento distinto al de la presentacion';
 END IF;
 IF NEW.tipo_evento='DECISION' AND
    NEW.fecha_evento > v_presentacion.fecha_presentacion + interval '24 hours' THEN
   RAISE EXCEPTION 'Decision demasiado alejada de la presentacion del aviso';
 END IF;
 IF NEW.tipo_evento='REVOCACION' THEN
   IF NEW.id_usuario IS NULL THEN
     RAISE EXCEPTION 'La revocacion requiere usuario autenticado';
   END IF;
   SELECT * INTO v_origen
   FROM lawware.consentimiento
   WHERE id_consentimiento=NEW.id_evento_origen
   FOR UPDATE;
   IF NOT FOUND OR v_origen.tipo_evento <> 'DECISION'
      OR v_origen.id_presentacion <> NEW.id_presentacion
      OR v_origen.id_aviso <> NEW.id_aviso
      OR v_origen.id_usuario IS DISTINCT FROM NEW.id_usuario
      OR v_origen.hash_evidencia IS NULL
      OR v_origen.fecha_evento >= NEW.fecha_evento THEN
      RAISE EXCEPTION 'Revocacion sin decision original valida del mismo titular';
   END IF;
 END IF;
 NEW.id_correlacion:=v_presentacion.id_correlacion;
 RETURN NEW;
END $fn$;

-- 4. Antes de aceptar cada finalidad, bloquear el padre para sellado concurrente
-- y comprobar el origen de cada revocacion.
CREATE OR REPLACE FUNCTION lawware.fn_finalidad_consentible()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,lawware,pg_temp AS $fn$
DECLARE
 v_evento lawware.consentimiento%ROWTYPE;
 v_requiere boolean;
 v_autorizada boolean;
BEGIN
 SELECT * INTO v_evento FROM lawware.consentimiento
 WHERE id_consentimiento=NEW.id_consentimiento FOR UPDATE;
 IF NOT FOUND OR v_evento.id_aviso IS DISTINCT FROM NEW.id_aviso THEN
   RAISE EXCEPTION 'Evento de consentimiento inexistente o aviso incorrecto';
 END IF;
 IF v_evento.hash_evidencia IS NOT NULL THEN
   RAISE EXCEPTION 'No pueden modificarse finalidades de un evento sellado';
 END IF;
 SELECT requiere_consentimiento INTO v_requiere
 FROM lawware.aviso_finalidad
 WHERE id_aviso=NEW.id_aviso AND id_finalidad=NEW.id_finalidad FOR SHARE;
 IF v_requiere IS DISTINCT FROM true THEN
   RAISE EXCEPTION 'Finalidad inexistente en aviso o sin consentimiento requerido';
 END IF;
 IF v_evento.tipo_evento='REVOCACION' THEN
   IF NEW.autorizado THEN RAISE EXCEPTION 'Revocacion no puede conceder una finalidad'; END IF;
   -- La decision fuente ya se bloqueo al insertar el evento; se vuelve a
   -- bloquear antes de decidir la finalidad para serializar revocaciones rivales.
   PERFORM 1 FROM lawware.consentimiento
   WHERE id_consentimiento=v_evento.id_evento_origen FOR UPDATE;
   SELECT cf.autorizado INTO v_autorizada
   FROM lawware.consentimiento_finalidad cf
   WHERE cf.id_consentimiento=v_evento.id_evento_origen
     AND cf.id_finalidad=NEW.id_finalidad;
   IF v_autorizada IS DISTINCT FROM true THEN
     RAISE EXCEPTION 'No se puede revocar una finalidad no autorizada en el evento original';
   END IF;
   IF EXISTS (
     SELECT 1 FROM lawware.consentimiento c
     JOIN lawware.consentimiento_finalidad cf
       ON cf.id_consentimiento=c.id_consentimiento
     WHERE c.id_evento_origen=v_evento.id_evento_origen
       AND c.tipo_evento='REVOCACION'
       AND c.id_consentimiento<>NEW.id_consentimiento
       AND cf.id_finalidad=NEW.id_finalidad
   ) THEN
      RAISE EXCEPTION 'La finalidad ya fue revocada respecto al evento original';
   END IF;
 END IF;
 NEW.fecha_decision:=clock_timestamp();
 RETURN NEW;
END $fn$;

-- 5. Calculo de sello de evidencia en PostgreSQL 16; no requiere pgcrypto.
-- Incluye VERSION DE FORMATO, ids, fechas UTC y TODAS las decisiones ordenadas.
-- No incluye IP ni id_usuario para permitir minimizacion/vinculacion posterior.
CREATE FUNCTION lawware.fn_hash_evidencia_calculado(p_id uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,lawware,pg_temp AS $fn$
 SELECT encode(sha256(convert_to(
   jsonb_build_object(
     'formato',1,
     'id_consentimiento',c.id_consentimiento::text,
     'id_presentacion',c.id_presentacion::text,
     'id_aviso',c.id_aviso::text,
     'correlacion',c.id_correlacion::text,
     'tipo_evento',c.tipo_evento,
     'evento_origen',c.id_evento_origen::text,
     'mecanismo',c.mecanismo,
     'fecha_utc',to_char(c.fecha_evento AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
     'finalidades',coalesce((
       SELECT jsonb_agg(jsonb_build_object('id',cf.id_finalidad::text,
           'autorizado',cf.autorizado,
           'fecha_utc',to_char(cf.fecha_decision AT TIME ZONE 'UTC',
                                'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'))
           ORDER BY cf.id_finalidad::text)
       FROM lawware.consentimiento_finalidad cf
       WHERE cf.id_consentimiento=c.id_consentimiento
     ),'[]'::jsonb)
   )::text,'UTF8')),'hex')
 FROM lawware.consentimiento c
 WHERE c.id_consentimiento=p_id;
$fn$;

-- Un evento puede insertarse y llenarse con finalidades durante la misma transaccion.
-- Solo fn_sellar_evento_consentimiento puede completar su hash.
CREATE OR REPLACE FUNCTION lawware.fn_consentimiento_solo_vinculacion()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $fn$
DECLARE v_presentacion_usuario uuid;
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Evento historico: DELETE prohibido'; END IF;
 -- Sellar una vez, verificando el hash calculado por la propia base.
 IF OLD.hash_evidencia IS NULL AND NEW.hash_evidencia IS NOT NULL
    AND (to_jsonb(NEW)-'hash_evidencia')=(to_jsonb(OLD)-'hash_evidencia')
    AND lower(btrim(NEW.hash_evidencia))=lawware.fn_hash_evidencia_calculado(OLD.id_consentimiento) THEN
   RETURN NEW;
 END IF;
 -- Vincular el usuario despues de validar la sesion de prerregistro.
 IF OLD.id_usuario IS NULL AND NEW.id_usuario IS NOT NULL
    AND (to_jsonb(NEW)-'id_usuario')=(to_jsonb(OLD)-'id_usuario') THEN
   SELECT id_usuario INTO v_presentacion_usuario
   FROM lawware.aviso_presentacion WHERE id_presentacion=OLD.id_presentacion;
   IF v_presentacion_usuario IS DISTINCT FROM NEW.id_usuario THEN
      RAISE EXCEPTION 'La presentacion no pertenece al usuario vinculado';
   END IF;
   RETURN NEW;
 END IF;
 RAISE EXCEPTION 'Evento de consentimiento inmutable salvo sellado y vinculacion controlados';
END $fn$;

CREATE FUNCTION lawware.fn_sellar_evento_consentimiento(p_id uuid,p_token_seguro text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,lawware,pg_temp AS $fn$
DECLARE v_evento lawware.consentimiento%ROWTYPE; v_hash text; v_num integer; v_esperadas integer;
BEGIN
 SELECT * INTO v_evento FROM lawware.consentimiento
 WHERE id_consentimiento=p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Evento inexistente'; END IF;
 IF v_evento.hash_evidencia IS NOT NULL THEN
   RAISE EXCEPTION 'El evento ya esta sellado';
 END IF;
 IF v_evento.id_usuario IS NULL THEN
   IF p_token_seguro IS NULL OR length(p_token_seguro)<32
      OR length(p_token_seguro)>256
      OR NOT EXISTS (
         SELECT 1 FROM lawware.aviso_presentacion p
         WHERE p.id_presentacion=v_evento.id_presentacion
           AND lower(btrim(p.hash_token_vinculacion))=
               encode(sha256(convert_to(p_token_seguro,'UTF8')),'hex')
      ) THEN
      RAISE EXCEPTION 'Se requiere el token autentico del prerregistro para sellar la decision';
   END IF;
 ELSIF v_evento.id_usuario IS DISTINCT FROM lawware.fn_app_user_id() THEN
   RAISE EXCEPTION 'El titular autenticado no corresponde al evento';
 END IF;
 SELECT count(*) INTO v_num FROM lawware.consentimiento_finalidad WHERE id_consentimiento=p_id;
 IF v_num=0 THEN RAISE EXCEPTION 'Evento incompleto: ninguna finalidad registrada'; END IF;
 IF v_evento.tipo_evento='DECISION' THEN
   SELECT count(*) INTO v_esperadas FROM lawware.aviso_finalidad
   WHERE id_aviso=v_evento.id_aviso AND requiere_consentimiento;
   IF v_num<>v_esperadas THEN RAISE EXCEPTION 'Decision incompleta: se requieren todas las elecciones sobre finalidades consentibles'; END IF;
 END IF;
 v_hash:=lawware.fn_hash_evidencia_calculado(p_id);
 UPDATE lawware.consentimiento
 SET hash_evidencia=v_hash WHERE id_consentimiento=p_id;
 RETURN v_hash;
END $fn$;

-- Comprobacion diferida al COMMIT: al menos una finalidad, TODAS las finalidades
-- consentibles en DECISION, integridad del hash y la secuencia temporal.
CREATE FUNCTION lawware.fn_comprobar_evento_completo()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,lawware,pg_temp AS $fn$
DECLARE
 v_evento lawware.consentimiento%ROWTYPE;
 v_num integer;
 v_esperadas integer;
BEGIN
 SELECT * INTO v_evento FROM lawware.consentimiento
 WHERE id_consentimiento=NEW.id_consentimiento;
 IF NOT FOUND THEN RETURN NULL; END IF;
 SELECT count(*) INTO v_num FROM lawware.consentimiento_finalidad
 WHERE id_consentimiento=v_evento.id_consentimiento;
 IF v_num = 0 THEN RAISE EXCEPTION 'Evento incompleto: ninguna finalidad registrada'; END IF;
 IF v_evento.tipo_evento='DECISION' THEN
   SELECT count(*) INTO v_esperadas FROM lawware.aviso_finalidad
   WHERE id_aviso=v_evento.id_aviso AND requiere_consentimiento;
   IF v_num <> v_esperadas THEN
     RAISE EXCEPTION 'Decision incompleta: se requieren todas las elecciones sobre finalidades consentibles';
   END IF;
 END IF;
 IF v_evento.hash_evidencia IS NULL OR
    lower(btrim(v_evento.hash_evidencia)) IS DISTINCT FROM
      lawware.fn_hash_evidencia_calculado(v_evento.id_consentimiento) THEN
   RAISE EXCEPTION 'Evento sin sello valido de integridad';
 END IF;
 IF EXISTS (
   SELECT 1 FROM lawware.consentimiento_finalidad cf
   WHERE cf.id_consentimiento=v_evento.id_consentimiento
     AND cf.fecha_decision < v_evento.fecha_evento
 ) THEN RAISE EXCEPTION 'Decisiones anteriores a la fecha del evento'; END IF;
 RETURN NULL;
END $fn$;
CREATE CONSTRAINT TRIGGER tr_consentimiento_completo
AFTER INSERT ON lawware.consentimiento
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
EXECUTE FUNCTION lawware.fn_comprobar_evento_completo();

-- 6. Presentacion mutable SOLO por vinculacion o minimizacion de IP.
CREATE OR REPLACE FUNCTION lawware.fn_presentacion_casi_inmutable()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $fn$
BEGIN
 IF TG_OP='UPDATE' THEN
   IF OLD.id_usuario IS NULL AND NEW.id_usuario IS NOT NULL
      AND (to_jsonb(NEW)-'id_usuario')=(to_jsonb(OLD)-'id_usuario') THEN
     RETURN NEW;
   END IF;
   IF OLD.direccion_ip IS NOT NULL AND NEW.direccion_ip IS NULL
      AND NEW.fecha_redaccion_ip IS NOT NULL
      AND (to_jsonb(NEW)-'direccion_ip'-'fecha_redaccion_ip')=
          (to_jsonb(OLD)-'direccion_ip'-'fecha_redaccion_ip') THEN
     RETURN NEW;
   END IF;
 END IF;
 RAISE EXCEPTION 'Presentacion historica inmutable salvo vincular titular o minimizar IP';
END $fn$;

-- La v2 registraba MINIMIZACION_IP manualmente. Ahora el trigger generico
-- audita el UPDATE y evitamos duplicados.
CREATE OR REPLACE FUNCTION lawware.fn_minimizar_ip_presentacion(p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,lawware,pg_temp AS $fn$
DECLARE v_n integer;
BEGIN
 UPDATE lawware.aviso_presentacion
 SET direccion_ip=NULL, fecha_redaccion_ip=clock_timestamp()
 WHERE id_presentacion=p_id AND direccion_ip IS NOT NULL;
 GET DIAGNOSTICS v_n=ROW_COUNT;
 RETURN v_n>0;
END $fn$;

-- El servicio debe haber validado Auth0 y el token de prerregistro (cookie servidor).
-- PostgreSQL compara SHA-256(token) y evita re-vinculaciones; NO sustituye Auth0.
CREATE FUNCTION lawware.fn_vincular_prerregistro(
 p_id_presentacion uuid, p_id_usuario uuid, p_token_seguro text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,lawware,pg_temp AS $fn$
DECLARE v_p lawware.aviso_presentacion%ROWTYPE;
BEGIN
 IF p_id_usuario IS DISTINCT FROM lawware.fn_app_user_id() THEN
   RAISE EXCEPTION 'La identidad Auth0 validada no corresponde al titular';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM lawware.usuario
  WHERE id_usuario=p_id_usuario AND auth0_id IS NOT NULL
    AND estado IN ('PENDIENTE_REGISTRO','ACTIVO')) THEN
   RAISE EXCEPTION 'Usuario autenticable inexistente';
 END IF;
 SELECT * INTO v_p FROM lawware.aviso_presentacion
 WHERE id_presentacion=p_id_presentacion FOR UPDATE;
 IF NOT FOUND OR p_token_seguro IS NULL
    OR length(p_token_seguro) < 32 OR length(p_token_seguro) > 256
    OR lower(btrim(v_p.hash_token_vinculacion)) IS DISTINCT FROM
      encode(sha256(convert_to(p_token_seguro,'UTF8')),'hex')
    OR v_p.id_usuario IS NOT NULL
    OR v_p.fecha_presentacion<clock_timestamp()-interval '24 hours' THEN
   RAISE EXCEPTION 'Prerregistro inexistente, expirado o ya vinculado';
 END IF;
 UPDATE lawware.aviso_presentacion SET id_usuario=p_id_usuario
 WHERE id_presentacion=p_id_presentacion;
 UPDATE lawware.consentimiento SET id_usuario=p_id_usuario
 WHERE id_presentacion=p_id_presentacion AND id_usuario IS NULL;
 RETURN true;
END $fn$;

-- Reforzar la insercion de auditoria: reloj y rol DB reales, nunca
-- valores suministrados por el cliente; solo claves contextuales aprobadas.
CREATE OR REPLACE FUNCTION lawware.fn_timestamp_auditoria()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $fn$
BEGIN
 NEW.fecha_evento:=clock_timestamp();
 NEW.rol_sesion_db:=left(session_user,80);
 NEW.version_esquema_evento:=1;
 IF NEW.datos_contexto IS NOT NULL AND EXISTS (
   SELECT 1 FROM jsonb_object_keys(NEW.datos_contexto) AS k(nombre)
   WHERE k.nombre <> ALL(ARRAY[
    'id_rol','id_permiso','numero_version','tipo_aviso','version',
    'tipo_evento','evento_origen','id_finalidad','autorizado','tipo',
    'razon','ruta_normalizada','metodo_http','clase_evento','id_modulo'
   ]::text[])
 ) THEN
   RAISE EXCEPTION 'datos_contexto incluye clave no permitida por la politica de minimizacion';
 END IF;
 RETURN NEW;
END $fn$;

-- 7. Formato del evento de auditoria y cobertura automatica de cambios.
-- Sustituir la auditoria RBAC v2 para evitar duplicados.
DROP TRIGGER tr_auditar_usuario_rol ON lawware.usuario_rol;
DROP TRIGGER tr_auditar_rol_permiso ON lawware.rol_permiso;

CREATE FUNCTION lawware.fn_auditar_cambio_relevante()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,lawware,pg_temp AS $fn$
DECLARE
 v_row jsonb; v_old jsonb; v_new jsonb;
 v_obj uuid; v_sujeto uuid; v_correlacion uuid;
 v_peticion uuid; v_actor uuid;
 v_servicio text; v_accion text; v_contexto jsonb;
 v_estado_anterior text; v_estado_nuevo text;
BEGIN
 v_old:=CASE WHEN TG_OP='INSERT' THEN '{}'::jsonb ELSE to_jsonb(OLD) END;
 v_new:=CASE WHEN TG_OP='DELETE' THEN '{}'::jsonb ELSE to_jsonb(NEW) END;
 v_row:=CASE WHEN TG_OP='DELETE' THEN v_old ELSE v_new END;
 v_actor:=lawware.fn_app_user_id();
 v_servicio:=coalesce(nullif(current_setting('app.service',true),''),'postgresql');
 v_peticion:=NULLIF(current_setting('app.request_id',true),'')::uuid;
 v_correlacion:=NULLIF(current_setting('app.correlation_id',true),'')::uuid;
 v_accion:=upper(TG_TABLE_NAME)||'_'||TG_OP;
 v_estado_anterior:=coalesce(v_old->>'estado',v_old->>'estado_general');
 v_estado_nuevo:=coalesce(v_new->>'estado',v_new->>'estado_general');
 v_contexto:='{}'::jsonb;

 IF TG_TABLE_NAME='usuario_rol' THEN
   v_obj:=(v_row->>'id_usuario_rol')::uuid;
   v_sujeto:=(v_row->>'id_usuario')::uuid;
   v_contexto:=jsonb_build_object('id_rol',v_row->>'id_rol');
 ELSIF TG_TABLE_NAME='rol_permiso' THEN
   v_contexto:=jsonb_build_object('id_rol',v_row->>'id_rol',
                                  'id_permiso',v_row->>'id_permiso');
 ELSIF TG_TABLE_NAME IN ('rol','permiso','finalidad_tratamiento') THEN
   v_obj:=(v_row->>(CASE WHEN TG_TABLE_NAME='finalidad_tratamiento' THEN 'id_finalidad' ELSE 'id_'||TG_TABLE_NAME END))::uuid;
 ELSIF TG_TABLE_NAME='aviso_finalidad' THEN
   v_obj:=(v_row->>'id_aviso')::uuid;
   v_contexto:=jsonb_build_object('id_finalidad',v_row->>'id_finalidad');
 ELSIF TG_TABLE_NAME='usuario' THEN
   v_obj:=(v_row->>'id_usuario')::uuid;
   v_sujeto:=v_obj;
 ELSIF TG_TABLE_NAME='modulo' THEN
   v_obj:=(v_row->>'id_modulo')::uuid;
 ELSIF TG_TABLE_NAME IN ('leccion','dilema','evaluacion') THEN
   v_obj:=(v_row->>('id_'||TG_TABLE_NAME))::uuid;
   v_contexto:=jsonb_build_object('id_modulo',v_row->>'id_modulo');
 ELSIF TG_TABLE_NAME='personaje' THEN
   v_obj:=(v_row->>'id_personaje')::uuid;
 ELSIF TG_TABLE_NAME IN ('leccion_version','dilema_version','evaluacion_version') THEN
   v_obj:=(v_row->>('id_'||TG_TABLE_NAME))::uuid;
   v_contexto:=jsonb_build_object('numero_version',v_row->>'numero_version');
 ELSIF TG_TABLE_NAME='aviso_privacidad' THEN
   v_obj:=(v_row->>'id_aviso')::uuid;
   v_contexto:=jsonb_build_object('tipo_aviso',v_row->>'tipo_aviso');
 ELSIF TG_TABLE_NAME='aviso_presentacion' THEN
   v_obj:=(v_row->>'id_presentacion')::uuid;
   v_sujeto:=(v_row->>'id_usuario')::uuid;
   v_correlacion:=(v_row->>'id_correlacion')::uuid;
   IF TG_OP='UPDATE' AND v_old->>'direccion_ip' IS NOT NULL
      AND v_new->>'direccion_ip' IS NULL THEN
     v_accion:='PRESENTACION_IP_MINIMIZADA';
   END IF;
 ELSIF TG_TABLE_NAME='consentimiento' THEN
   v_obj:=(v_row->>'id_consentimiento')::uuid;
   v_sujeto:=(v_row->>'id_usuario')::uuid;
   v_correlacion:=(v_row->>'id_correlacion')::uuid;
   v_contexto:=jsonb_build_object('tipo_evento',v_row->>'tipo_evento',
                                  'evento_origen',v_row->>'id_evento_origen');
   IF TG_OP='UPDATE' AND v_old->>'hash_evidencia' IS NULL
      AND v_new->>'hash_evidencia' IS NOT NULL THEN
     v_accion:='CONSENTIMIENTO_SELLADO';
   END IF;
 ELSIF TG_TABLE_NAME='consentimiento_finalidad' THEN
   v_obj:=(v_row->>'id_consentimiento')::uuid;
   v_contexto:=jsonb_build_object('id_finalidad',v_row->>'id_finalidad',
                                  'autorizado',v_row->'autorizado');
   SELECT id_usuario,id_correlacion INTO v_sujeto,v_correlacion
   FROM lawware.consentimiento WHERE id_consentimiento=v_obj;
 ELSIF TG_TABLE_NAME='solicitud_privacidad' THEN
   v_obj:=(v_row->>'id_solicitud')::uuid;
   v_sujeto:=(v_row->>'id_usuario')::uuid;
   v_contexto:=jsonb_build_object('tipo',v_row->>'tipo');
 END IF;

 INSERT INTO lawware.auditoria
 (id_usuario_actor,accion,tipo_entidad,id_objeto,resultado,datos_contexto,
  id_correlacion,id_peticion,tipo_actor,servicio_origen,id_usuario_afectado,
  estado_anterior,estado_nuevo,version_esquema_evento,rol_sesion_db)
 VALUES(v_actor,v_accion,TG_TABLE_NAME,v_obj,'EXITO',v_contexto,
  coalesce(v_correlacion,gen_random_uuid()),coalesce(v_peticion,gen_random_uuid()),
  CASE WHEN v_actor IS NOT NULL THEN 'USUARIO' ELSE 'SERVICIO' END,
  left(v_servicio,80),v_sujeto,left(v_estado_anterior,80),left(v_estado_nuevo,80),1,left(session_user,80));
 RETURN NULL;
END $fn$;

CREATE TRIGGER tr_auditoria_rol AFTER INSERT OR UPDATE OR DELETE ON lawware.rol
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_permiso AFTER INSERT OR UPDATE OR DELETE ON lawware.permiso
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_finalidad_tratamiento AFTER INSERT OR UPDATE OR DELETE ON lawware.finalidad_tratamiento
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_aviso_finalidad AFTER INSERT OR UPDATE OR DELETE ON lawware.aviso_finalidad
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();

CREATE TRIGGER tr_auditoria_usuario
AFTER INSERT OR UPDATE ON lawware.usuario
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_modulo
AFTER INSERT OR UPDATE OR DELETE ON lawware.modulo
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_leccion
AFTER INSERT OR UPDATE OR DELETE ON lawware.leccion
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_dilema
AFTER INSERT OR UPDATE OR DELETE ON lawware.dilema
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_evaluacion
AFTER INSERT OR UPDATE OR DELETE ON lawware.evaluacion
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_personaje
AFTER INSERT OR UPDATE OR DELETE ON lawware.personaje
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_usuario_rol
AFTER INSERT OR UPDATE OR DELETE ON lawware.usuario_rol
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_rol_permiso
AFTER INSERT OR UPDATE OR DELETE ON lawware.rol_permiso
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_leccion_version
AFTER INSERT OR UPDATE OR DELETE ON lawware.leccion_version
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_dilema_version
AFTER INSERT OR UPDATE OR DELETE ON lawware.dilema_version
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_evaluacion_version
AFTER INSERT OR UPDATE OR DELETE ON lawware.evaluacion_version
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_aviso_privacidad
AFTER INSERT OR UPDATE OR DELETE ON lawware.aviso_privacidad
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_aviso_presentacion
AFTER INSERT OR UPDATE OF id_usuario,direccion_ip ON lawware.aviso_presentacion
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_consentimiento
AFTER INSERT OR UPDATE OF hash_evidencia,id_usuario ON lawware.consentimiento
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_consentimiento_finalidad
AFTER INSERT ON lawware.consentimiento_finalidad
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();
CREATE TRIGGER tr_auditoria_solicitud_privacidad
AFTER INSERT OR UPDATE ON lawware.solicitud_privacidad
FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_cambio_relevante();

-- 8. Privilegios: funciones de seguridad no ejecutables por PUBLIC ni cliente general.
REVOKE ALL ON FUNCTION lawware.fn_verificar_hash_aviso() FROM PUBLIC;
REVOKE ALL ON FUNCTION lawware.fn_hash_evidencia_calculado(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION lawware.fn_sellar_evento_consentimiento(uuid,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION lawware.fn_comprobar_evento_completo() FROM PUBLIC;
REVOKE ALL ON FUNCTION lawware.fn_vincular_prerregistro(uuid,uuid,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION lawware.fn_auditar_cambio_relevante() FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA lawware FROM PUBLIC;
GRANT EXECUTE ON FUNCTION lawware.fn_sellar_evento_consentimiento(uuid,text),
  lawware.fn_vincular_prerregistro(uuid,uuid,text)
 TO lawware_privacy_service;
-- El servicio solo llama la funcion de vinculo, no modifica usuario en crudo.
REVOKE UPDATE(id_usuario) ON lawware.consentimiento FROM lawware_privacy_service;
-- Los triggers escriben como propietario; no permitir fabricacion directa de eventos.
REVOKE INSERT ON lawware.auditoria FROM lawware_audit_writer;
-- Los nuevos campos de auditoria no conceden UPDATE ni DELETE a cuentas runtime.
-- RLS de v2 ya contiene acceso de privacidad para lawware_privacy_service.

COMMENT ON COLUMN lawware.consentimiento.hash_evidencia IS
 'SHA-256 del JSONB canonicalizado v1 del evento y sus finalidades, calculado y sellado por la base. No es una firma digital ni prueba identidad por si solo.';
COMMENT ON COLUMN lawware.aviso_presentacion.id_correlacion IS
 'Identificador de flujo de privacidad; puede unir varias peticiones HTTP del mismo prerregistro.';
COMMENT ON COLUMN lawware.aviso_presentacion.hash_token_vinculacion IS
 'SHA-256 de un secreto aleatorio generado por backend para vincular el prerregistro; nunca guardar el token en texto claro.';
COMMENT ON COLUMN lawware.auditoria.id_peticion IS
 'ID de peticion HTTP proveniente del backend validado. No representa prueba de identidad por si solo.';

COMMIT;
