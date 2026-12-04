-- LawWare v2.2 - modelo logico aprobado.
-- Requiere v2.0 + v2.1 y una base de desarrollo sin datos de negocio.
-- No aplicar directamente a produccion: una base poblada requiere migracion de datos.
BEGIN;
SET LOCAL search_path = lawware, pg_catalog;

DO $preflight$
BEGIN
  IF EXISTS (SELECT 1 FROM usuario LIMIT 1)
     OR EXISTS (SELECT 1 FROM modulo LIMIT 1)
     OR EXISTS (SELECT 1 FROM leccion LIMIT 1)
     OR EXISTS (SELECT 1 FROM dilema LIMIT 1)
     OR EXISTS (SELECT 1 FROM aviso_presentacion LIMIT 1)
     OR EXISTS (SELECT 1 FROM consentimiento LIMIT 1)
     OR EXISTS (SELECT 1 FROM auditoria LIMIT 1) THEN
    RAISE EXCEPTION 'v2.2 requiere una BD de desarrollo sin datos de negocio ni evidencia historica';
  END IF;
END
$preflight$;

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lawware_profile_service') THEN
    EXECUTE 'CREATE ROLE lawware_profile_service NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS';
  END IF;
END
$roles$;
GRANT USAGE ON SCHEMA lawware TO lawware_profile_service;

REVOKE SELECT(nombre) ON usuario FROM lawware_app;
ALTER TABLE usuario
  DROP COLUMN nombre,
  ADD COLUMN nombres varchar(150) NOT NULL,
  ADD COLUMN apellidos varchar(150) NOT NULL,
  ADD COLUMN tipo_usuario varchar(20) NOT NULL,
  ADD COLUMN ultimo_acceso_exitoso_en timestamptz,
  ADD CONSTRAINT ck_usuario_nombres CHECK (btrim(nombres) <> ''),
  ADD CONSTRAINT ck_usuario_apellidos CHECK (btrim(apellidos) <> ''),
  ADD CONSTRAINT ck_usuario_tipo CHECK (
    tipo_usuario IN ('ESTUDIANTE','MAESTRO','MAESTRO_TI','PUBLICO_GENERAL')
  );

CREATE TABLE perfil_usuario (
  id_usuario uuid PRIMARY KEY REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
  institucion_educativa varchar(180),
  matricula varchar(100),
  foto_perfil_ref text,
  fecha_actualizacion timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT ck_perfil_institucion CHECK (
    institucion_educativa IS NULL OR btrim(institucion_educativa) <> ''
  ),
  CONSTRAINT ck_perfil_matricula CHECK (matricula IS NULL OR btrim(matricula) <> ''),
  CONSTRAINT ck_perfil_foto CHECK (foto_perfil_ref IS NULL OR btrim(foto_perfil_ref) <> '')
);

CREATE FUNCTION fn_validar_perfil_usuario()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, lawware
AS $$
DECLARE v_tipo text;
BEGIN
  SELECT tipo_usuario INTO v_tipo
  FROM lawware.usuario
  WHERE id_usuario = NEW.id_usuario;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No existe la cuenta del perfil' USING ERRCODE = '23503';
  END IF;

  IF v_tipo = 'PUBLICO_GENERAL'
     AND (NEW.institucion_educativa IS NOT NULL OR NEW.matricula IS NOT NULL) THEN
    RAISE EXCEPTION 'Publico general no admite institucion ni matricula' USING ERRCODE = '23514';
  ELSIF v_tipo = 'ESTUDIANTE'
     AND (NEW.institucion_educativa IS NULL OR NEW.matricula IS NULL) THEN
    RAISE EXCEPTION 'Estudiante requiere institucion y matricula' USING ERRCODE = '23514';
  ELSIF v_tipo IN ('MAESTRO','MAESTRO_TI')
     AND (NEW.institucion_educativa IS NULL OR NEW.matricula IS NOT NULL) THEN
    RAISE EXCEPTION 'Maestro requiere institucion y no admite matricula' USING ERRCODE = '23514';
  END IF;

  NEW.fecha_actualizacion := clock_timestamp();
  RETURN NEW;
END
$$;
CREATE TRIGGER tr_validar_perfil_usuario
BEFORE INSERT OR UPDATE ON perfil_usuario
FOR EACH ROW EXECUTE FUNCTION fn_validar_perfil_usuario();

CREATE TABLE terminos_condiciones_version (
  id_terminos_version uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  version varchar(40) NOT NULL UNIQUE,
  titulo varchar(180) NOT NULL,
  contenido text NOT NULL,
  hash_contenido char(64) NOT NULL,
  estado varchar(12) NOT NULL DEFAULT 'BORRADOR'
    CHECK (estado IN ('BORRADOR','VIGENTE','RETIRADA')),
  creado_por uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
  fecha_creacion timestamptz NOT NULL DEFAULT clock_timestamp(),
  fecha_publicacion timestamptz,
  fecha_vigencia timestamptz,
  CONSTRAINT ck_terminos_publicacion CHECK (
    (estado='BORRADOR' AND fecha_publicacion IS NULL AND fecha_vigencia IS NULL)
    OR (estado<>'BORRADOR' AND fecha_publicacion IS NOT NULL AND fecha_vigencia IS NOT NULL)
  )
);
CREATE UNIQUE INDEX uq_terminos_vigentes ON terminos_condiciones_version(estado)
WHERE estado = 'VIGENTE';

CREATE FUNCTION fn_proteger_version_terminos()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, lawware
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Las versiones legales son historicas y no se eliminan' USING ERRCODE = '55000';
  END IF;

  IF OLD.estado <> 'BORRADOR'
     AND (NEW.version, NEW.titulo, NEW.contenido, NEW.hash_contenido, NEW.creado_por)
         IS DISTINCT FROM
         (OLD.version, OLD.titulo, OLD.contenido, OLD.hash_contenido, OLD.creado_por) THEN
    RAISE EXCEPTION 'Una version legal publicada es inmutable; cree otra version' USING ERRCODE = '55000';
  END IF;

  IF OLD.estado <> 'BORRADOR' AND NEW.estado NOT IN (OLD.estado,'RETIRADA') THEN
    RAISE EXCEPTION 'No se puede reactivar una version legal retirada' USING ERRCODE = '55000';
  END IF;

  IF NEW.estado = 'VIGENTE' AND OLD.estado = 'BORRADOR' THEN
    NEW.fecha_publicacion := clock_timestamp();
    NEW.fecha_vigencia := COALESCE(NEW.fecha_vigencia, NEW.fecha_publicacion);
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER tr_proteger_version_terminos
BEFORE UPDATE OR DELETE ON terminos_condiciones_version
FOR EACH ROW EXECUTE FUNCTION fn_proteger_version_terminos();

CREATE FUNCTION fn_preparar_version_terminos()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, lawware
AS $$
BEGIN
  NEW.hash_contenido := encode(sha256(convert_to(NEW.contenido, 'UTF8')), 'hex');
  IF NEW.estado = 'VIGENTE' THEN
    NEW.fecha_publicacion := clock_timestamp();
    NEW.fecha_vigencia := COALESCE(NEW.fecha_vigencia, NEW.fecha_publicacion);
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER tr_preparar_version_terminos
BEFORE INSERT OR UPDATE OF version, titulo, contenido, hash_contenido ON terminos_condiciones_version
FOR EACH ROW EXECUTE FUNCTION fn_preparar_version_terminos();

CREATE TABLE aceptacion_aviso_privacidad (
  id_aceptacion_aviso uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  id_usuario uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
  id_aviso uuid NOT NULL REFERENCES aviso_privacidad(id_aviso) ON DELETE RESTRICT,
  aceptado_en timestamptz NOT NULL DEFAULT clock_timestamp(),
  mecanismo varchar(24) NOT NULL DEFAULT 'CASILLA_EXPLICITA'
    CHECK (mecanismo = 'CASILLA_EXPLICITA'),
  UNIQUE (id_usuario, id_aviso)
);

CREATE TABLE aceptacion_terminos_condiciones (
  id_aceptacion_terminos uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  id_usuario uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
  id_terminos_version uuid NOT NULL REFERENCES terminos_condiciones_version(id_terminos_version) ON DELETE RESTRICT,
  aceptado_en timestamptz NOT NULL DEFAULT clock_timestamp(),
  mecanismo varchar(24) NOT NULL DEFAULT 'CASILLA_EXPLICITA'
    CHECK (mecanismo = 'CASILLA_EXPLICITA'),
  UNIQUE (id_usuario, id_terminos_version)
);

CREATE FUNCTION fn_preparar_aceptacion_legal()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, lawware
AS $$
DECLARE v_estado text;
BEGIN
  IF TG_TABLE_NAME = 'aceptacion_aviso_privacidad' THEN
    SELECT estado INTO v_estado FROM lawware.aviso_privacidad WHERE id_aviso = NEW.id_aviso;
  ELSE
    SELECT estado INTO v_estado FROM lawware.terminos_condiciones_version
    WHERE id_terminos_version = NEW.id_terminos_version;
  END IF;

  IF v_estado IS DISTINCT FROM 'VIGENTE' THEN
    RAISE EXCEPTION 'Solo se acepta una version legal vigente' USING ERRCODE = '23514';
  END IF;

  NEW.aceptado_en := clock_timestamp();
  NEW.mecanismo := 'CASILLA_EXPLICITA';
  RETURN NEW;
END
$$;
CREATE TRIGGER tr_preparar_aceptacion_aviso
BEFORE INSERT ON aceptacion_aviso_privacidad
FOR EACH ROW EXECUTE FUNCTION fn_preparar_aceptacion_legal();
CREATE TRIGGER tr_preparar_aceptacion_terminos
BEFORE INSERT ON aceptacion_terminos_condiciones
FOR EACH ROW EXECUTE FUNCTION fn_preparar_aceptacion_legal();

CREATE FUNCTION fn_historial_legal_inmutable()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, lawware
AS $$
BEGIN
  RAISE EXCEPTION 'La evidencia de aceptacion es inmutable' USING ERRCODE = '55000';
END
$$;
CREATE TRIGGER tr_aceptacion_aviso_inmutable
BEFORE UPDATE OR DELETE ON aceptacion_aviso_privacidad
FOR EACH ROW EXECUTE FUNCTION fn_historial_legal_inmutable();
CREATE TRIGGER tr_aceptacion_terminos_inmutable
BEFORE UPDATE OR DELETE ON aceptacion_terminos_condiciones
FOR EACH ROW EXECUTE FUNCTION fn_historial_legal_inmutable();

CREATE FUNCTION fn_validar_usuario_activo_modelo()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, lawware
AS $$
DECLARE
  v_id_usuario uuid;
  v_estado text;
  v_tipo text;
  v_institucion text;
  v_matricula text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_id_usuario := OLD.id_usuario;
  ELSE
    v_id_usuario := NEW.id_usuario;
  END IF;

  SELECT estado, tipo_usuario INTO v_estado, v_tipo
  FROM lawware.usuario WHERE id_usuario = v_id_usuario;
  IF NOT FOUND OR v_estado <> 'ACTIVO' THEN
    RETURN NULL;
  END IF;

  SELECT institucion_educativa, matricula INTO v_institucion, v_matricula
  FROM lawware.perfil_usuario WHERE id_usuario = v_id_usuario;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Una cuenta activa requiere perfil' USING ERRCODE = '23514';
  END IF;
  IF v_tipo = 'ESTUDIANTE' AND (v_institucion IS NULL OR v_matricula IS NULL) THEN
    RAISE EXCEPTION 'Una cuenta Estudiante activa requiere institucion y matricula' USING ERRCODE = '23514';
  ELSIF v_tipo IN ('MAESTRO','MAESTRO_TI') AND (v_institucion IS NULL OR v_matricula IS NOT NULL) THEN
    RAISE EXCEPTION 'Una cuenta docente activa requiere institucion y no admite matricula' USING ERRCODE = '23514';
  ELSIF v_tipo = 'PUBLICO_GENERAL' AND (v_institucion IS NOT NULL OR v_matricula IS NOT NULL) THEN
    RAISE EXCEPTION 'Una cuenta de publico general activa no admite afiliacion' USING ERRCODE = '23514';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM lawware.aceptacion_aviso_privacidad WHERE id_usuario = v_id_usuario)
     OR NOT EXISTS (SELECT 1 FROM lawware.aceptacion_terminos_condiciones WHERE id_usuario = v_id_usuario) THEN
    RAISE EXCEPTION 'Una cuenta activa requiere aceptacion independiente de aviso y terminos' USING ERRCODE = '23514';
  END IF;
  RETURN NULL;
END
$$;
CREATE CONSTRAINT TRIGGER ct_usuario_activo_modelo
AFTER INSERT OR UPDATE ON usuario
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION fn_validar_usuario_activo_modelo();
CREATE CONSTRAINT TRIGGER ct_perfil_usuario_activo_modelo
AFTER INSERT OR UPDATE OR DELETE ON perfil_usuario
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION fn_validar_usuario_activo_modelo();
CREATE CONSTRAINT TRIGGER ct_aceptacion_aviso_usuario_activo
AFTER INSERT ON aceptacion_aviso_privacidad
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION fn_validar_usuario_activo_modelo();
CREATE CONSTRAINT TRIGGER ct_aceptacion_terminos_usuario_activo
AFTER INSERT ON aceptacion_terminos_condiciones
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION fn_validar_usuario_activo_modelo();

ALTER TABLE modulo
  ADD COLUMN creado_por uuid REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
  ADD COLUMN audiencia varchar(24);
ALTER TABLE modulo
  ALTER COLUMN creado_por SET NOT NULL,
  ALTER COLUMN audiencia SET NOT NULL,
  ADD CONSTRAINT ck_modulo_audiencia CHECK (audiencia IN ('ESTUDIANTES','PUBLICO_GENERAL'));

DROP VIEW v_lecciones_publicadas;
ALTER TABLE leccion_version
  DROP COLUMN contenido,
  ADD COLUMN introduccion text NOT NULL,
  ADD COLUMN idea_clave text NOT NULL,
  ADD COLUMN subtitulo varchar(180) NOT NULL,
  ADD COLUMN explicacion text NOT NULL,
  ADD COLUMN consejo_warry text;
ALTER TABLE dilema_version
  ADD COLUMN id_leccion_version uuid NOT NULL REFERENCES leccion_version(id_leccion_version) ON DELETE RESTRICT,
  ADD COLUMN pregunta text NOT NULL,
  ADD COLUMN frase_personaje varchar(200),
  ADD COLUMN consejo_warry varchar(250),
  ADD CONSTRAINT uq_dilema_version_seccion UNIQUE (id_leccion_version);
ALTER TABLE nodo_dilema
  ADD COLUMN titulo varchar(180);
ALTER TABLE nodo_dilema
  ADD CONSTRAINT ck_nodo_resultado_titulo CHECK (
    (tipo_nodo = 'RESULTADO' AND titulo IS NOT NULL AND btrim(titulo) <> '')
    OR (tipo_nodo <> 'RESULTADO' AND titulo IS NULL)
  );

CREATE OR REPLACE FUNCTION fn_validar_publicacion()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, lawware
AS $$
DECLARE n integer; n_mal integer;
BEGIN
  IF NEW.estado <> 'PUBLICADA' OR OLD.estado = 'PUBLICADA' THEN
    RETURN NEW;
  END IF;
  IF OLD.estado <> 'BORRADOR' OR NEW.fecha_publicacion IS NULL THEN
    RAISE EXCEPTION 'Transicion de publicacion invalida';
  END IF;

  IF TG_TABLE_NAME = 'leccion_version' THEN
    IF NULLIF(btrim(NEW.titulo), '') IS NULL
       OR NULLIF(btrim(NEW.introduccion), '') IS NULL
       OR NULLIF(btrim(NEW.idea_clave), '') IS NULL
       OR NULLIF(btrim(NEW.subtitulo), '') IS NULL
       OR NULLIF(btrim(NEW.explicacion), '') IS NULL THEN
      RAISE EXCEPTION 'La seccion necesita titulo e informacion completa';
    END IF;
  ELSIF TG_TABLE_NAME = 'dilema_version' THEN
    SELECT count(*) INTO n FROM lawware.nodo_dilema
    WHERE id_dilema_version = NEW.id_dilema_version AND es_inicial;
    IF n <> 1 THEN RAISE EXCEPTION 'Dilema sin exactamente un nodo inicial'; END IF;
    SELECT count(*) INTO n FROM lawware.nodo_dilema
    WHERE id_dilema_version = NEW.id_dilema_version
      AND tipo_nodo = 'RESULTADO' AND es_final;
    IF n < 1 THEN RAISE EXCEPTION 'Dilema sin resultado final'; END IF;
    SELECT count(*) INTO n_mal
    FROM lawware.nodo_dilema nd
    WHERE nd.id_dilema_version = NEW.id_dilema_version
      AND nd.tipo_nodo = 'DECISION'
      AND NOT EXISTS (
        SELECT 1 FROM lawware.opcion_decision od
        WHERE od.id_nodo_origen = nd.id_nodo
      );
    IF n_mal > 0 THEN RAISE EXCEPTION 'Dilema con nodo de decision sin opciones'; END IF;
  ELSIF TG_TABLE_NAME = 'evaluacion_version' THEN
    SELECT count(*) INTO n FROM lawware.pregunta
    WHERE id_evaluacion_version = NEW.id_evaluacion_version;
    IF n < 1 THEN RAISE EXCEPTION 'Evaluacion sin preguntas'; END IF;
    SELECT count(*) INTO n_mal
    FROM lawware.pregunta p
    WHERE p.id_evaluacion_version = NEW.id_evaluacion_version
      AND p.tipo_pregunta = 'OPCION_MULTIPLE'
      AND ((SELECT count(*) FROM lawware.opcion_pregunta op WHERE op.id_pregunta = p.id_pregunta) < 2
        OR (SELECT count(*) FROM lawware.opcion_pregunta op
            WHERE op.id_pregunta = p.id_pregunta AND op.es_correcta) <> 1);
    IF n_mal > 0 THEN
      RAISE EXCEPTION 'Opcion multiple necesita al menos dos opciones y exactamente una correcta';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE FUNCTION fn_validar_dilema_seccion()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, lawware
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM lawware.dilema d
    JOIN lawware.leccion l ON l.id_modulo = d.id_modulo
    JOIN lawware.leccion_version lv ON lv.id_leccion = l.id_leccion
    WHERE d.id_dilema = NEW.id_dilema
      AND lv.id_leccion_version = NEW.id_leccion_version
  ) THEN
    RAISE EXCEPTION 'El caso y su seccion deben pertenecer al mismo mundo' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER tr_validar_dilema_seccion
BEFORE INSERT OR UPDATE OF id_dilema, id_leccion_version ON dilema_version
FOR EACH ROW EXECUTE FUNCTION fn_validar_dilema_seccion();

CREATE FUNCTION fn_validar_opcion_resultado()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, lawware
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM lawware.nodo_dilema n
    WHERE n.id_nodo = NEW.id_nodo_destino
      AND n.id_dilema_version = NEW.id_dilema_version
      AND n.tipo_nodo = 'RESULTADO'
  ) THEN
    RAISE EXCEPTION 'Cada opcion debe apuntar a un resultado de su version de caso' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER tr_validar_opcion_resultado
BEFORE INSERT OR UPDATE OF id_nodo_destino, id_dilema_version ON opcion_decision
FOR EACH ROW EXECUTE FUNCTION fn_validar_opcion_resultado();

CREATE TABLE avance_mundo (
  id_usuario uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
  id_modulo uuid NOT NULL REFERENCES modulo(id_modulo) ON DELETE RESTRICT,
  id_ultima_leccion_version uuid NOT NULL REFERENCES leccion_version(id_leccion_version) ON DELETE RESTRICT,
  estado varchar(16) NOT NULL DEFAULT 'EN_PROGRESO'
    CHECK (estado IN ('EN_PROGRESO','COMPLETADO')),
  fecha_actualizacion timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (id_usuario, id_modulo)
);

CREATE FUNCTION fn_validar_avance_mundo()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, lawware
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM lawware.leccion_version lv
    JOIN lawware.leccion l USING (id_leccion)
    WHERE lv.id_leccion_version = NEW.id_ultima_leccion_version
      AND l.id_modulo = NEW.id_modulo
  ) THEN
    RAISE EXCEPTION 'La ultima seccion debe pertenecer al mundo indicado' USING ERRCODE = '23514';
  END IF;
  NEW.fecha_actualizacion := clock_timestamp();
  RETURN NEW;
END
$$;
CREATE TRIGGER tr_validar_avance_mundo
BEFORE INSERT OR UPDATE ON avance_mundo
FOR EACH ROW EXECUTE FUNCTION fn_validar_avance_mundo();

CREATE TABLE insignia (
  id_insignia uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  id_modulo uuid NOT NULL REFERENCES modulo(id_modulo) ON DELETE RESTRICT,
  titulo varchar(120) NOT NULL,
  descripcion text NOT NULL,
  icono_ref text,
  estado varchar(12) NOT NULL DEFAULT 'ACTIVA' CHECK (estado IN ('ACTIVA','INACTIVA')),
  fecha_creacion timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (id_insignia, id_modulo),
  CONSTRAINT ck_insignia_icono CHECK (icono_ref IS NULL OR btrim(icono_ref) <> '')
);

CREATE TABLE evento_aprendizaje (
  id_evento_aprendizaje uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  id_usuario uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
  tipo_evento varchar(24) NOT NULL
    CHECK (tipo_evento IN ('ACTIVIDAD_COMPLETADA','MODULO_COMPLETADO','INSIGNIA_OTORGADA')),
  id_modulo uuid NOT NULL REFERENCES modulo(id_modulo) ON DELETE RESTRICT,
  id_leccion_version uuid REFERENCES leccion_version(id_leccion_version) ON DELETE RESTRICT,
  id_dilema_version uuid REFERENCES dilema_version(id_dilema_version) ON DELETE RESTRICT,
  id_evaluacion_version uuid REFERENCES evaluacion_version(id_evaluacion_version) ON DELETE RESTRICT,
  id_insignia uuid,
  id_evento_origen uuid REFERENCES evento_aprendizaje(id_evento_aprendizaje) ON DELETE RESTRICT,
  clave_idempotencia varchar(160) NOT NULL,
  xp_otorgado integer NOT NULL DEFAULT 0 CHECK (xp_otorgado >= 0),
  ocurrido_en timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT uq_evento_usuario_idempotencia UNIQUE (id_usuario, clave_idempotencia),
  CONSTRAINT fk_evento_insignia_modulo FOREIGN KEY (id_insignia, id_modulo)
    REFERENCES insignia(id_insignia, id_modulo) ON DELETE RESTRICT,
  CONSTRAINT ck_evento_forma CHECK (
    (tipo_evento = 'ACTIVIDAD_COMPLETADA'
      AND num_nonnulls(id_leccion_version, id_dilema_version, id_evaluacion_version) = 1
      AND id_insignia IS NULL AND id_evento_origen IS NULL)
    OR (tipo_evento = 'MODULO_COMPLETADO'
      AND id_leccion_version IS NULL AND id_dilema_version IS NULL
      AND id_evaluacion_version IS NULL AND id_insignia IS NULL AND id_evento_origen IS NULL)
    OR (tipo_evento = 'INSIGNIA_OTORGADA'
      AND id_leccion_version IS NULL AND id_dilema_version IS NULL
      AND id_evaluacion_version IS NULL AND id_insignia IS NOT NULL AND id_evento_origen IS NOT NULL
      AND xp_otorgado = 0)
  )
);
CREATE UNIQUE INDEX uq_evento_modulo_completado
  ON evento_aprendizaje(id_usuario, id_modulo)
  WHERE tipo_evento = 'MODULO_COMPLETADO';
CREATE UNIQUE INDEX uq_evento_insignia_obtenida
  ON evento_aprendizaje(id_usuario, id_insignia)
  WHERE tipo_evento = 'INSIGNIA_OTORGADA';
CREATE INDEX ix_evento_aprendizaje_usuario_fecha
  ON evento_aprendizaje(id_usuario, ocurrido_en DESC);

CREATE FUNCTION fn_validar_evento_aprendizaje()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, lawware
AS $$
DECLARE
  v_modulo uuid;
  v_origen lawware.evento_aprendizaje%ROWTYPE;
BEGIN
  NEW.ocurrido_en := clock_timestamp();

  IF NEW.tipo_evento = 'ACTIVIDAD_COMPLETADA' THEN
    IF NEW.id_leccion_version IS NOT NULL THEN
      SELECT l.id_modulo INTO v_modulo
      FROM lawware.leccion_version lv JOIN lawware.leccion l USING (id_leccion)
      WHERE lv.id_leccion_version = NEW.id_leccion_version;
    ELSIF NEW.id_dilema_version IS NOT NULL THEN
      SELECT d.id_modulo INTO v_modulo
      FROM lawware.dilema_version dv JOIN lawware.dilema d USING (id_dilema)
      WHERE dv.id_dilema_version = NEW.id_dilema_version;
    ELSE
      SELECT e.id_modulo INTO v_modulo
      FROM lawware.evaluacion_version ev JOIN lawware.evaluacion e USING (id_evaluacion)
      WHERE ev.id_evaluacion_version = NEW.id_evaluacion_version;
    END IF;
    IF v_modulo IS DISTINCT FROM NEW.id_modulo THEN
      RAISE EXCEPTION 'La actividad no pertenece al mundo indicado' USING ERRCODE = '23514';
    END IF;
  ELSIF NEW.tipo_evento = 'INSIGNIA_OTORGADA' THEN
    SELECT * INTO v_origen FROM lawware.evento_aprendizaje
    WHERE id_evento_aprendizaje = NEW.id_evento_origen;
    IF NOT FOUND OR v_origen.tipo_evento <> 'MODULO_COMPLETADO'
       OR v_origen.id_usuario <> NEW.id_usuario OR v_origen.id_modulo <> NEW.id_modulo THEN
      RAISE EXCEPTION 'La insignia requiere completar el mismo modulo por el mismo usuario' USING ERRCODE = '23514';
    END IF;
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER tr_validar_evento_aprendizaje
BEFORE INSERT ON evento_aprendizaje
FOR EACH ROW EXECUTE FUNCTION fn_validar_evento_aprendizaje();

CREATE FUNCTION fn_evento_aprendizaje_append_only()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, lawware
AS $$
BEGIN
  RAISE EXCEPTION 'El ledger de aprendizaje es inmutable' USING ERRCODE = '55000';
END
$$;
CREATE TRIGGER tr_evento_aprendizaje_append_only
BEFORE UPDATE OR DELETE ON evento_aprendizaje
FOR EACH ROW EXECUTE FUNCTION fn_evento_aprendizaje_append_only();

CREATE FUNCTION fn_emitir_insignias_modulo()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, lawware
AS $$
DECLARE v_modulo uuid;
BEGIN
  IF TG_TABLE_NAME = 'evento_aprendizaje' THEN
    IF NEW.tipo_evento <> 'MODULO_COMPLETADO' THEN
      RETURN NULL;
    END IF;
    v_modulo := NEW.id_modulo;
    INSERT INTO lawware.evento_aprendizaje(
      id_usuario, tipo_evento, id_modulo, id_insignia, id_evento_origen,
      clave_idempotencia, xp_otorgado
    )
    SELECT NEW.id_usuario, 'INSIGNIA_OTORGADA', NEW.id_modulo, i.id_insignia,
           NEW.id_evento_aprendizaje, 'insignia:' || i.id_insignia::text, 0
    FROM lawware.insignia i
    WHERE i.id_modulo = v_modulo AND i.estado = 'ACTIVA'
    ON CONFLICT DO NOTHING;
  ELSE
    IF NEW.estado <> 'ACTIVA' THEN
      RETURN NULL;
    END IF;
    INSERT INTO lawware.evento_aprendizaje(
      id_usuario, tipo_evento, id_modulo, id_insignia, id_evento_origen,
      clave_idempotencia, xp_otorgado
    )
    SELECT e.id_usuario, 'INSIGNIA_OTORGADA', e.id_modulo, NEW.id_insignia,
           e.id_evento_aprendizaje, 'insignia:' || NEW.id_insignia::text, 0
    FROM lawware.evento_aprendizaje e
    WHERE e.id_modulo = NEW.id_modulo AND e.tipo_evento = 'MODULO_COMPLETADO'
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NULL;
END
$$;
CREATE TRIGGER tr_insignia_al_completar_modulo
AFTER INSERT ON evento_aprendizaje
FOR EACH ROW EXECUTE FUNCTION fn_emitir_insignias_modulo();
CREATE TRIGGER tr_insignia_nueva_modulo_completado
AFTER INSERT OR UPDATE OF estado ON insignia
FOR EACH ROW EXECUTE FUNCTION fn_emitir_insignias_modulo();

CREATE FUNCTION fn_modulo_visible(p_id_modulo uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, lawware
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM lawware.modulo m
    JOIN lawware.usuario u ON u.id_usuario = lawware.fn_app_user_id()
    WHERE m.id_modulo = p_id_modulo
      AND (m.audiencia = 'PUBLICO_GENERAL'
           OR (m.audiencia = 'ESTUDIANTES' AND u.tipo_usuario = 'ESTUDIANTE'))
  )
$$;

CREATE OR REPLACE VIEW v_modulos_publicados WITH (security_barrier=true) AS
SELECT id_modulo, titulo, descripcion, nivel, orden, audiencia
FROM modulo m
WHERE estado = 'PUBLICADO' AND fn_modulo_visible(m.id_modulo);

CREATE VIEW v_lecciones_publicadas WITH (security_barrier=true) AS
SELECT v.id_leccion_version, v.id_leccion, v.numero_version, v.titulo,
       v.introduccion, v.idea_clave, v.subtitulo, v.explicacion, v.consejo_warry
FROM leccion_version v
JOIN leccion l USING (id_leccion)
JOIN modulo m ON m.id_modulo = l.id_modulo
WHERE v.estado = 'PUBLICADA' AND l.estado_general = 'ACTIVO'
  AND m.estado = 'PUBLICADO' AND fn_modulo_visible(m.id_modulo);

DROP VIEW v_dilemas_publicados;
CREATE VIEW v_dilemas_publicados WITH (security_barrier=true) AS
SELECT dv.id_dilema_version, dv.id_dilema, dv.numero_version,
       dv.titulo, dv.descripcion, dv.id_leccion_version, dv.pregunta,
       dv.frase_personaje, dv.consejo_warry
FROM dilema_version dv
JOIN dilema d USING (id_dilema)
JOIN leccion_version lv ON lv.id_leccion_version = dv.id_leccion_version
JOIN leccion l ON l.id_leccion = lv.id_leccion
JOIN modulo m ON m.id_modulo = d.id_modulo
WHERE dv.estado = 'PUBLICADA' AND d.estado_general = 'ACTIVO'
  AND lv.estado = 'PUBLICADA' AND l.estado_general = 'ACTIVO'
  AND m.estado = 'PUBLICADO' AND fn_modulo_visible(m.id_modulo);

CREATE OR REPLACE VIEW v_nodos_publicados WITH (security_barrier=true) AS
SELECT nd.id_nodo, nd.id_dilema_version, nd.contenido,
       nd.tipo_nodo, nd.es_inicial, nd.es_final, nd.titulo
FROM nodo_dilema nd
JOIN dilema_version dv USING (id_dilema_version)
JOIN dilema d USING (id_dilema)
JOIN modulo m ON m.id_modulo = d.id_modulo
WHERE dv.estado = 'PUBLICADA' AND d.estado_general = 'ACTIVO'
  AND m.estado = 'PUBLICADO' AND fn_modulo_visible(m.id_modulo);

CREATE OR REPLACE VIEW v_decisiones_publicadas WITH (security_barrier=true) AS
SELECT od.id_opcion, od.id_dilema_version, od.id_nodo_origen,
       od.id_nodo_destino, od.texto, od.orden
FROM opcion_decision od
JOIN dilema_version dv USING (id_dilema_version)
JOIN dilema d USING (id_dilema)
JOIN modulo m ON m.id_modulo = d.id_modulo
WHERE dv.estado = 'PUBLICADA' AND d.estado_general = 'ACTIVO'
  AND m.estado = 'PUBLICADO' AND fn_modulo_visible(m.id_modulo);

CREATE OR REPLACE VIEW v_evaluaciones_publicadas WITH (security_barrier=true) AS
SELECT v.id_evaluacion_version, v.id_evaluacion, v.numero_version, v.titulo, v.descripcion
FROM evaluacion_version v
JOIN evaluacion e USING (id_evaluacion)
JOIN modulo m ON m.id_modulo = e.id_modulo
WHERE v.estado = 'PUBLICADA' AND e.estado_general = 'ACTIVO'
  AND m.estado = 'PUBLICADO' AND fn_modulo_visible(m.id_modulo);

CREATE OR REPLACE VIEW v_preguntas_publicadas WITH (security_barrier=true) AS
SELECT p.id_pregunta, p.id_evaluacion_version, p.texto,
       p.tipo_pregunta, p.puntaje, p.orden
FROM pregunta p
JOIN evaluacion_version v USING (id_evaluacion_version)
JOIN evaluacion e USING (id_evaluacion)
JOIN modulo m ON m.id_modulo = e.id_modulo
WHERE v.estado = 'PUBLICADA' AND e.estado_general = 'ACTIVO'
  AND m.estado = 'PUBLICADO' AND fn_modulo_visible(m.id_modulo);

CREATE OR REPLACE VIEW v_opciones_publicadas WITH (security_barrier=true) AS
SELECT op.id_opcion_pregunta, op.id_pregunta, op.texto, op.orden
FROM opcion_pregunta op
JOIN pregunta p USING (id_pregunta)
JOIN evaluacion_version v USING (id_evaluacion_version)
JOIN evaluacion e USING (id_evaluacion)
JOIN modulo m ON m.id_modulo = e.id_modulo
WHERE v.estado = 'PUBLICADA' AND e.estado_general = 'ACTIVO'
  AND m.estado = 'PUBLICADO' AND fn_modulo_visible(m.id_modulo);

CREATE VIEW v_progreso_usuario WITH (security_barrier=true) AS
WITH usuario_actual AS (
  SELECT lawware.fn_app_user_id() AS id_usuario
  WHERE lawware.fn_app_user_id() IS NOT NULL
),
eventos AS (
  SELECT e.* FROM lawware.evento_aprendizaje e
  JOIN usuario_actual u USING (id_usuario)
),
dias_activos AS (
  SELECT DISTINCT (ocurrido_en AT TIME ZONE 'UTC')::date AS dia
  FROM eventos
  WHERE tipo_evento = 'ACTIVIDAD_COMPLETADA'
),
ancla_racha AS (
  SELECT max(dia) AS dia
  FROM dias_activos
  WHERE dia >= (clock_timestamp() AT TIME ZONE 'UTC')::date - 1
),
islas_racha AS (
  SELECT dia, dia - row_number() OVER (ORDER BY dia)::int AS grupo
  FROM dias_activos
),
racha AS (
  SELECT count(*)::integer AS dias
  FROM islas_racha
  WHERE grupo = (SELECT grupo FROM islas_racha WHERE dia = (SELECT dia FROM ancla_racha))
),
secciones_disponibles AS (
  SELECT DISTINCT lv.id_leccion_version
  FROM lawware.leccion_version lv
  JOIN lawware.leccion l USING (id_leccion)
  JOIN lawware.modulo m ON m.id_modulo = l.id_modulo
  WHERE lv.estado = 'PUBLICADA' AND l.estado_general = 'ACTIVO'
    AND m.estado = 'PUBLICADO' AND lawware.fn_modulo_visible(m.id_modulo)
),
secciones_completadas AS (
  SELECT DISTINCT COALESCE(e.id_leccion_version, dv.id_leccion_version) AS id_leccion_version
  FROM eventos e
  LEFT JOIN lawware.dilema_version dv ON dv.id_dilema_version = e.id_dilema_version
  WHERE e.tipo_evento = 'ACTIVIDAD_COMPLETADA'
    AND COALESCE(e.id_leccion_version, dv.id_leccion_version) IS NOT NULL
),
resumen AS (
  SELECT
    COALESCE(sum(xp_otorgado), 0)::bigint AS xp_total,
    count(DISTINCT id_modulo) FILTER (WHERE tipo_evento = 'MODULO_COMPLETADO')::integer AS modulos_completados,
    count(DISTINCT id_insignia) FILTER (WHERE tipo_evento = 'INSIGNIA_OTORGADA')::integer AS insignias_obtenidas
  FROM eventos
)
SELECT u.id_usuario, r.xp_total, r.modulos_completados,
       r.insignias_obtenidas, COALESCE(s.dias, 0) AS racha_dias,
       CASE WHEN (SELECT count(*) FROM secciones_disponibles) = 0 THEN 0::numeric
         ELSE round(
           (SELECT count(*) FROM secciones_completadas c
            JOIN secciones_disponibles d USING (id_leccion_version))::numeric * 100
           / (SELECT count(*) FROM secciones_disponibles), 2)
       END AS porcentaje_avance
FROM usuario_actual u
CROSS JOIN resumen r
CROSS JOIN racha s;

CREATE VIEW v_insignias_usuario WITH (security_barrier=true) AS
SELECT e.id_usuario, i.id_insignia, i.id_modulo, i.titulo, i.descripcion,
       i.icono_ref, e.ocurrido_en AS obtenida_en
FROM lawware.evento_aprendizaje e
JOIN lawware.insignia i
  ON i.id_insignia = e.id_insignia AND i.id_modulo = e.id_modulo
WHERE e.tipo_evento = 'INSIGNIA_OTORGADA'
  AND e.id_usuario = lawware.fn_app_user_id();

CREATE VIEW v_aviso_privacidad_vigente WITH (security_barrier=true) AS
SELECT id_aviso, version, tipo_aviso, contenido, hash_contenido,
       fecha_publicacion, fecha_vigencia
FROM lawware.aviso_privacidad
WHERE estado = 'VIGENTE';

CREATE VIEW v_terminos_condiciones_vigentes WITH (security_barrier=true) AS
SELECT id_terminos_version, version, titulo, contenido, hash_contenido,
       fecha_publicacion, fecha_vigencia
FROM lawware.terminos_condiciones_version
WHERE estado = 'VIGENTE';

ALTER TABLE avance_leccion ENABLE ROW LEVEL SECURITY;
ALTER TABLE perfil_usuario ENABLE ROW LEVEL SECURITY;
ALTER TABLE aceptacion_aviso_privacidad ENABLE ROW LEVEL SECURITY;
ALTER TABLE aceptacion_terminos_condiciones ENABLE ROW LEVEL SECURITY;
ALTER TABLE avance_mundo ENABLE ROW LEVEL SECURITY;
ALTER TABLE evento_aprendizaje ENABLE ROW LEVEL SECURITY;

CREATE POLICY p_perfil_usuario_owner ON perfil_usuario
  FOR SELECT TO lawware_app USING (id_usuario = lawware.fn_app_user_id());
CREATE POLICY p_perfil_usuario_service ON perfil_usuario
  FOR ALL TO lawware_profile_service
  USING (id_usuario = lawware.fn_app_user_id())
  WITH CHECK (id_usuario = lawware.fn_app_user_id());
CREATE POLICY p_perfil_usuario_auth ON perfil_usuario
  FOR ALL TO lawware_auth_service USING (true) WITH CHECK (true);
CREATE POLICY p_perfil_usuario_admin ON perfil_usuario
  FOR SELECT TO lawware_admin_service USING (true);

CREATE POLICY p_aceptacion_aviso_owner ON aceptacion_aviso_privacidad
  FOR SELECT TO lawware_app USING (id_usuario = lawware.fn_app_user_id());
CREATE POLICY p_aceptacion_aviso_privacy ON aceptacion_aviso_privacidad
  FOR ALL TO lawware_privacy_service USING (true) WITH CHECK (true);
CREATE POLICY p_aceptacion_terminos_owner ON aceptacion_terminos_condiciones
  FOR SELECT TO lawware_app USING (id_usuario = lawware.fn_app_user_id());
CREATE POLICY p_aceptacion_terminos_privacy ON aceptacion_terminos_condiciones
  FOR ALL TO lawware_privacy_service USING (true) WITH CHECK (true);

CREATE POLICY p_avance_mundo_owner ON avance_mundo
  FOR SELECT TO lawware_app USING (id_usuario = lawware.fn_app_user_id());
CREATE POLICY p_avance_mundo_service ON avance_mundo
  FOR ALL TO lawware_progress_service
  USING (id_usuario = lawware.fn_app_user_id())
  WITH CHECK (id_usuario = lawware.fn_app_user_id());

CREATE POLICY p_evento_aprendizaje_owner ON evento_aprendizaje
  FOR SELECT TO lawware_app USING (id_usuario = lawware.fn_app_user_id());
CREATE POLICY p_evento_aprendizaje_progress ON evento_aprendizaje
  FOR ALL TO lawware_progress_service
  USING (id_usuario = lawware.fn_app_user_id())
  WITH CHECK (id_usuario = lawware.fn_app_user_id());

REVOKE UPDATE ON usuario FROM lawware_auth_service;
GRANT UPDATE(auth0_id, estado, fecha_activacion, fecha_actualizacion, ultimo_acceso_exitoso_en)
  ON usuario TO lawware_auth_service;
GRANT SELECT(nombres, apellidos, tipo_usuario) ON usuario TO lawware_editor_service;
GRANT SELECT(nombres, apellidos, correo, estado, fecha_registro, fecha_activacion, tipo_usuario)
  ON usuario TO lawware_app;
GRANT SELECT ON perfil_usuario, aceptacion_aviso_privacidad, aceptacion_terminos_condiciones
  TO lawware_app;
GRANT SELECT, INSERT, UPDATE ON perfil_usuario TO lawware_profile_service, lawware_auth_service;
GRANT SELECT ON perfil_usuario TO lawware_admin_service;
GRANT SELECT, INSERT ON aceptacion_aviso_privacidad, aceptacion_terminos_condiciones
  TO lawware_privacy_service;
GRANT SELECT, INSERT, UPDATE ON avance_mundo TO lawware_progress_service;
GRANT SELECT, INSERT ON evento_aprendizaje TO lawware_progress_service;
GRANT SELECT ON evento_aprendizaje, avance_mundo, insignia TO lawware_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON terminos_condiciones_version TO lawware_admin_service;
GRANT SELECT ON terminos_condiciones_version TO lawware_privacy_service;
GRANT SELECT, INSERT, UPDATE, DELETE ON modulo TO lawware_editor_service;
GRANT SELECT ON modulo TO lawware_progress_service;
GRANT SELECT ON v_progreso_usuario, v_insignias_usuario,
  v_modulos_publicados, v_lecciones_publicadas, v_dilemas_publicados,
  v_nodos_publicados, v_decisiones_publicadas, v_evaluaciones_publicadas,
  v_preguntas_publicadas, v_opciones_publicadas,
  v_aviso_privacidad_vigente, v_terminos_condiciones_vigentes TO lawware_app;
GRANT EXECUTE ON FUNCTION fn_modulo_visible(uuid) TO lawware_app, lawware_progress_service;
GRANT EXECUTE ON FUNCTION lawware.fn_app_user_id() TO lawware_profile_service;

REVOKE ALL ON FUNCTION fn_validar_perfil_usuario() FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_proteger_version_terminos() FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_preparar_version_terminos() FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_preparar_aceptacion_legal() FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_historial_legal_inmutable() FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_validar_usuario_activo_modelo() FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_validar_dilema_seccion() FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_validar_opcion_resultado() FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_validar_avance_mundo() FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_validar_evento_aprendizaje() FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_evento_aprendizaje_append_only() FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_emitir_insignias_modulo() FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_modulo_visible(uuid) FROM PUBLIC;

COMMENT ON COLUMN usuario.ultimo_acceso_exitoso_en IS 'Instante UTC actualizado solo tras autenticar correctamente.';
COMMENT ON COLUMN perfil_usuario.foto_perfil_ref IS 'Referencia al objeto de imagen; no almacenar bytes ni rutas locales del navegador.';
COMMENT ON TABLE evento_aprendizaje IS 'Ledger canonico e inmutable para XP, actividad diaria, avance, modulos e insignias.';
COMMENT ON TABLE avance_mundo IS 'Proyeccion reconstruible con la ultima seccion visitada para reanudar.';

COMMIT;
