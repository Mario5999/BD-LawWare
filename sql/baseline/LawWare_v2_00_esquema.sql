-- LawWare v2.0 - Instalacion LIMPIA PostgreSQL 16+ (NO es migracion)
-- Ejecutar en una BD vacia con un rol owner/migrador de confianza.
-- No usar el schema anterior en produccion sin migracion revisada.
BEGIN;
CREATE SCHEMA IF NOT EXISTS lawware;
REVOKE ALL ON SCHEMA lawware FROM PUBLIC;
SET LOCAL search_path = lawware, pg_catalog;

-- IDENTIDAD / AUTORIZACION (5)
CREATE TABLE usuario (
 id_usuario uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 auth0_id varchar(255) UNIQUE,
 nombre varchar(150) NOT NULL,
 correo varchar(320) NOT NULL,
 estado varchar(24) NOT NULL DEFAULT 'PENDIENTE_REGISTRO'
   CHECK (estado IN ('PENDIENTE_REGISTRO','ACTIVO','BLOQUEADO','INACTIVO','ANONIMIZADO')),
 fecha_registro timestamptz NOT NULL DEFAULT clock_timestamp(),
 fecha_activacion timestamptz,
 fecha_actualizacion timestamptz NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT ck_usuario_autenticado CHECK (estado <> 'ACTIVO' OR auth0_id IS NOT NULL)
);
CREATE UNIQUE INDEX uq_usuario_correo_ci ON usuario (lower(btrim(correo)));
CREATE TABLE rol (
 id_rol uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 codigo varchar(60) NOT NULL UNIQUE,
 nombre varchar(100) NOT NULL UNIQUE,
 descripcion text NOT NULL,
 estado varchar(12) NOT NULL DEFAULT 'ACTIVO' CHECK(estado IN ('ACTIVO','INACTIVO'))
);
CREATE TABLE permiso (
 id_permiso uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 codigo varchar(80) NOT NULL UNIQUE,
 nombre varchar(120) NOT NULL,
 descripcion text NOT NULL,
 estado varchar(12) NOT NULL DEFAULT 'ACTIVO' CHECK(estado IN ('ACTIVO','INACTIVO'))
);
CREATE TABLE usuario_rol (
 id_usuario_rol uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_usuario uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 id_rol uuid NOT NULL REFERENCES rol(id_rol) ON DELETE RESTRICT,
 fecha_asignacion timestamptz NOT NULL DEFAULT clock_timestamp(),
 fecha_fin timestamptz,
 asignado_por uuid REFERENCES usuario(id_usuario) ON DELETE SET NULL,
 estado varchar(12) NOT NULL DEFAULT 'ACTIVO' CHECK(estado IN ('ACTIVO','INACTIVO')),
 CONSTRAINT ck_usuario_rol_fechas CHECK(fecha_fin IS NULL OR fecha_fin >= fecha_asignacion),
 CONSTRAINT ck_usuario_rol_estado_fecha CHECK ((estado='ACTIVO' AND fecha_fin IS NULL) OR (estado='INACTIVO' AND fecha_fin IS NOT NULL))
);
CREATE UNIQUE INDEX uq_usuario_rol_activo ON usuario_rol(id_usuario,id_rol) WHERE estado='ACTIVO';
CREATE TABLE rol_permiso (
 id_rol uuid NOT NULL REFERENCES rol(id_rol) ON DELETE CASCADE,
 id_permiso uuid NOT NULL REFERENCES permiso(id_permiso) ON DELETE CASCADE,
 PRIMARY KEY(id_rol,id_permiso)
);

-- MODULOS / LECCIONES (4 contando avance)
CREATE TABLE modulo (
 id_modulo uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 titulo varchar(180) NOT NULL,
 descripcion text NOT NULL,
 nivel varchar(14) NOT NULL CHECK(nivel IN ('BASICO','INTERMEDIO','AVANZADO')),
 estado varchar(12) NOT NULL DEFAULT 'BORRADOR' CHECK(estado IN ('BORRADOR','PUBLICADO','INACTIVO')),
 orden integer NOT NULL CHECK(orden>0),
 fecha_creacion timestamptz NOT NULL DEFAULT clock_timestamp(),
 fecha_actualizacion timestamptz NOT NULL DEFAULT clock_timestamp()
);
-- Sin modulo.creado_por: modulos predefinidos por el sistema (pendiente requisito).
CREATE TABLE leccion (
 id_leccion uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_modulo uuid NOT NULL REFERENCES modulo(id_modulo) ON DELETE RESTRICT,
 orden integer NOT NULL CHECK(orden>0),
 estado_general varchar(12) NOT NULL DEFAULT 'ACTIVO' CHECK(estado_general IN ('ACTIVO','INACTIVO')),
 creado_por uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 fecha_creacion timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(id_modulo,orden)
);
CREATE TABLE leccion_version (
 id_leccion_version uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_leccion uuid NOT NULL REFERENCES leccion(id_leccion) ON DELETE RESTRICT,
 numero_version int NOT NULL CHECK(numero_version>0),
 titulo varchar(180) NOT NULL,
 contenido text NOT NULL,
 estado varchar(12) NOT NULL DEFAULT 'BORRADOR' CHECK(estado IN ('BORRADOR','PUBLICADA','RETIRADA')),
 creado_por uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 fecha_creacion timestamptz NOT NULL DEFAULT clock_timestamp(),
 fecha_publicacion timestamptz,
 UNIQUE(id_leccion,numero_version),
 CONSTRAINT ck_leccion_publicacion CHECK((estado='BORRADOR' AND fecha_publicacion IS NULL) OR (estado<>'BORRADOR' AND fecha_publicacion IS NOT NULL))
);
CREATE UNIQUE INDEX uq_leccion_publicada ON leccion_version(id_leccion) WHERE estado='PUBLICADA';
CREATE TABLE avance_leccion (
 id_usuario uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 id_leccion_version uuid NOT NULL REFERENCES leccion_version(id_leccion_version) ON DELETE RESTRICT,
 estado varchar(16) NOT NULL CHECK(estado IN ('EN_PROGRESO','COMPLETADA')),
 fecha_inicio timestamptz,
 fecha_completado timestamptz,
 fecha_actualizacion timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(id_usuario,id_leccion_version),
 CHECK (fecha_completado IS NULL OR (fecha_inicio IS NOT NULL AND fecha_completado >= fecha_inicio))
);

-- DILEMAS (8)
CREATE TABLE dilema (
 id_dilema uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_modulo uuid NOT NULL REFERENCES modulo(id_modulo) ON DELETE RESTRICT,
 estado_general varchar(12) NOT NULL DEFAULT 'ACTIVO' CHECK(estado_general IN ('ACTIVO','INACTIVO')),
 creado_por uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 fecha_creacion timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE dilema_version (
 id_dilema_version uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_dilema uuid NOT NULL REFERENCES dilema(id_dilema) ON DELETE RESTRICT,
 numero_version int NOT NULL CHECK(numero_version>0),
 titulo varchar(180) NOT NULL,
 descripcion text NOT NULL,
 estado varchar(12) NOT NULL DEFAULT 'BORRADOR' CHECK(estado IN ('BORRADOR','PUBLICADA','RETIRADA')),
 creado_por uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 fecha_creacion timestamptz NOT NULL DEFAULT clock_timestamp(),
 fecha_publicacion timestamptz,
 UNIQUE(id_dilema,numero_version),
 CHECK((estado='BORRADOR' AND fecha_publicacion IS NULL) OR (estado<>'BORRADOR' AND fecha_publicacion IS NOT NULL))
);
CREATE UNIQUE INDEX uq_dilema_publicada ON dilema_version(id_dilema) WHERE estado='PUBLICADA';
CREATE TABLE personaje (
 id_personaje uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 nombre varchar(120) NOT NULL,
 descripcion text NOT NULL,
 imagen_referencia text,
 estado varchar(12) NOT NULL DEFAULT 'ACTIVO' CHECK(estado IN ('ACTIVO','INACTIVO'))
);
CREATE TABLE dilema_version_personaje (
 id_dilema_version uuid NOT NULL REFERENCES dilema_version(id_dilema_version) ON DELETE RESTRICT,
 id_personaje uuid NOT NULL REFERENCES personaje(id_personaje) ON DELETE RESTRICT,
 rol_narrativo varchar(120),
 -- Snapshots para que cambios futuros de personaje NO reescriban el dilema publicado.
 nombre_snapshot varchar(120) NOT NULL,
 descripcion_snapshot text NOT NULL,
 imagen_snapshot text,
 PRIMARY KEY(id_dilema_version,id_personaje)
);
CREATE TABLE nodo_dilema (
 id_nodo uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_dilema_version uuid NOT NULL REFERENCES dilema_version(id_dilema_version) ON DELETE RESTRICT,
 contenido text NOT NULL,
 tipo_nodo varchar(12) NOT NULL CHECK(tipo_nodo IN ('NARRATIVO','DECISION','RESULTADO')),
 es_inicial boolean NOT NULL DEFAULT false,
 es_final boolean NOT NULL DEFAULT false,
 orden_referencia int CHECK(orden_referencia>0),
 UNIQUE(id_nodo,id_dilema_version)
);
CREATE UNIQUE INDEX uq_nodo_inicial ON nodo_dilema(id_dilema_version) WHERE es_inicial;
CREATE TABLE opcion_decision (
 id_opcion uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_dilema_version uuid NOT NULL,
 id_nodo_origen uuid NOT NULL,
 id_nodo_destino uuid NOT NULL,
 texto text NOT NULL,
 orden int NOT NULL CHECK(orden>0),
 CONSTRAINT fk_opcion_origen_version FOREIGN KEY(id_nodo_origen,id_dilema_version)
   REFERENCES nodo_dilema(id_nodo,id_dilema_version) ON DELETE RESTRICT,
 CONSTRAINT fk_opcion_destino_version FOREIGN KEY(id_nodo_destino,id_dilema_version)
   REFERENCES nodo_dilema(id_nodo,id_dilema_version) ON DELETE RESTRICT,
 UNIQUE(id_opcion,id_dilema_version),
 UNIQUE(id_nodo_origen,orden)
);
CREATE TABLE sesion_dilema (
 id_sesion_dilema uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_usuario uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 id_dilema_version uuid NOT NULL REFERENCES dilema_version(id_dilema_version) ON DELETE RESTRICT,
 id_nodo_actual uuid,
 fecha_inicio timestamptz NOT NULL DEFAULT clock_timestamp(),
 fecha_fin timestamptz,
 estado varchar(16) NOT NULL DEFAULT 'EN_PROGRESO' CHECK(estado IN ('EN_PROGRESO','COMPLETADA','ABANDONADA')),
 FOREIGN KEY(id_nodo_actual,id_dilema_version)
   REFERENCES nodo_dilema(id_nodo,id_dilema_version) ON DELETE RESTRICT,
 UNIQUE(id_sesion_dilema,id_dilema_version),
 CHECK(fecha_fin IS NULL OR fecha_fin >= fecha_inicio)
);
CREATE TABLE decision_usuario_dilema (
 id_decision_usuario uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_sesion_dilema uuid NOT NULL,
 id_dilema_version uuid NOT NULL,
 id_opcion uuid NOT NULL,
 secuencia int NOT NULL CHECK(secuencia>0),
 fecha_seleccion timestamptz NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT fk_decision_sesion_version FOREIGN KEY(id_sesion_dilema,id_dilema_version)
   REFERENCES sesion_dilema(id_sesion_dilema,id_dilema_version) ON DELETE RESTRICT,
 CONSTRAINT fk_decision_opcion_version FOREIGN KEY(id_opcion,id_dilema_version)
   REFERENCES opcion_decision(id_opcion,id_dilema_version) ON DELETE RESTRICT,
 UNIQUE(id_sesion_dilema,secuencia)
);

-- EVALUACIONES (6)
CREATE TABLE evaluacion (
 id_evaluacion uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_modulo uuid NOT NULL REFERENCES modulo(id_modulo) ON DELETE RESTRICT,
 estado_general varchar(12) NOT NULL DEFAULT 'ACTIVO' CHECK(estado_general IN ('ACTIVO','INACTIVO')),
 creado_por uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 fecha_creacion timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE evaluacion_version (
 id_evaluacion_version uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_evaluacion uuid NOT NULL REFERENCES evaluacion(id_evaluacion) ON DELETE RESTRICT,
 numero_version int NOT NULL CHECK(numero_version>0),
 titulo varchar(180) NOT NULL,
 descripcion text,
 estado varchar(12) NOT NULL DEFAULT 'BORRADOR' CHECK(estado IN ('BORRADOR','PUBLICADA','RETIRADA')),
 creado_por uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 fecha_creacion timestamptz NOT NULL DEFAULT clock_timestamp(),
 fecha_publicacion timestamptz,
 UNIQUE(id_evaluacion,numero_version),
 CHECK((estado='BORRADOR' AND fecha_publicacion IS NULL) OR (estado<>'BORRADOR' AND fecha_publicacion IS NOT NULL))
);
CREATE UNIQUE INDEX uq_evaluacion_publicada ON evaluacion_version(id_evaluacion) WHERE estado='PUBLICADA';
CREATE TABLE pregunta (
 id_pregunta uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_evaluacion_version uuid NOT NULL REFERENCES evaluacion_version(id_evaluacion_version) ON DELETE RESTRICT,
 texto text NOT NULL,
 tipo_pregunta varchar(20) NOT NULL CHECK(tipo_pregunta IN ('OPCION_MULTIPLE','COMPLETAR')),
 puntaje numeric(7,2) NOT NULL CHECK(puntaje>0),
 orden int NOT NULL CHECK(orden>0),
 respuesta_esperada text,
 retroalimentacion_general text,
 UNIQUE(id_pregunta,id_evaluacion_version),
 UNIQUE(id_evaluacion_version,orden),
 CHECK(tipo_pregunta<>'COMPLETAR' OR NULLIF(btrim(respuesta_esperada),'') IS NOT NULL)
);
CREATE TABLE opcion_pregunta (
 id_opcion_pregunta uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_pregunta uuid NOT NULL REFERENCES pregunta(id_pregunta) ON DELETE RESTRICT,
 texto text NOT NULL,
 es_correcta boolean NOT NULL DEFAULT false,
 retroalimentacion text,
 orden int NOT NULL CHECK(orden>0),
 UNIQUE(id_opcion_pregunta,id_pregunta),
 UNIQUE(id_pregunta,orden)
);
CREATE TABLE intento_evaluacion (
 id_intento uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_usuario uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 id_evaluacion_version uuid NOT NULL REFERENCES evaluacion_version(id_evaluacion_version) ON DELETE RESTRICT,
 fecha_inicio timestamptz NOT NULL DEFAULT clock_timestamp(),
 fecha_fin timestamptz,
 estado varchar(16) NOT NULL DEFAULT 'EN_PROGRESO' CHECK(estado IN ('EN_PROGRESO','FINALIZADO','CANCELADO')),
 puntuacion_obtenida numeric(9,2) NOT NULL DEFAULT 0 CHECK(puntuacion_obtenida>=0),
 UNIQUE(id_intento,id_evaluacion_version),
 CHECK(fecha_fin IS NULL OR fecha_fin >= fecha_inicio)
);
CREATE TABLE respuesta_intento (
 id_respuesta uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_intento uuid NOT NULL,
 id_evaluacion_version uuid NOT NULL,
 id_pregunta uuid NOT NULL,
 id_opcion_pregunta uuid,
 respuesta_texto text,
 es_correcta boolean NOT NULL DEFAULT false,
 puntaje_obtenido numeric(7,2) NOT NULL DEFAULT 0 CHECK(puntaje_obtenido>=0),
 fecha_respuesta timestamptz NOT NULL DEFAULT clock_timestamp(),
 CONSTRAINT fk_respuesta_intento_version FOREIGN KEY(id_intento,id_evaluacion_version)
   REFERENCES intento_evaluacion(id_intento,id_evaluacion_version) ON DELETE RESTRICT,
 CONSTRAINT fk_respuesta_pregunta_version FOREIGN KEY(id_pregunta,id_evaluacion_version)
   REFERENCES pregunta(id_pregunta,id_evaluacion_version) ON DELETE RESTRICT,
 CONSTRAINT fk_respuesta_opcion_pregunta FOREIGN KEY(id_opcion_pregunta,id_pregunta)
   REFERENCES opcion_pregunta(id_opcion_pregunta,id_pregunta) ON DELETE RESTRICT,
 UNIQUE(id_intento,id_pregunta),
 CHECK((id_opcion_pregunta IS NULL AND NULLIF(btrim(respuesta_texto),'') IS NOT NULL)
       OR (id_opcion_pregunta IS NOT NULL AND respuesta_texto IS NULL))
);

-- PRIVACIDAD (7; se agrega aviso_presentacion por separacion aviso/consentimiento)
CREATE TABLE aviso_privacidad (
 id_aviso uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 version varchar(40) NOT NULL,
 tipo_aviso varchar(14) NOT NULL CHECK(tipo_aviso IN ('INTEGRAL','SIMPLIFICADO','CORTO')),
 contenido text NOT NULL,
 hash_contenido char(64) NOT NULL CHECK(hash_contenido ~ '^[0-9a-fA-F]{64}$'),
 fecha_publicacion timestamptz,
 fecha_vigencia timestamptz,
 estado varchar(12) NOT NULL DEFAULT 'BORRADOR' CHECK(estado IN ('BORRADOR','VIGENTE','HISTORICO','RETIRADO')),
 creado_por uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 UNIQUE(version,tipo_aviso),
 CHECK(estado='BORRADOR' OR fecha_publicacion IS NOT NULL)
);
CREATE UNIQUE INDEX uq_aviso_vigente_tipo ON aviso_privacidad(tipo_aviso) WHERE estado='VIGENTE';
CREATE TABLE finalidad_tratamiento (
 id_finalidad uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 codigo varchar(80) NOT NULL UNIQUE,
 nombre varchar(160) NOT NULL,
 descripcion text NOT NULL,
 estado varchar(12) NOT NULL DEFAULT 'ACTIVO' CHECK(estado IN ('ACTIVO','INACTIVO'))
);
CREATE TABLE aviso_finalidad (
 id_aviso uuid NOT NULL REFERENCES aviso_privacidad(id_aviso) ON DELETE RESTRICT,
 id_finalidad uuid NOT NULL REFERENCES finalidad_tratamiento(id_finalidad) ON DELETE RESTRICT,
 es_necesaria_servicio boolean NOT NULL DEFAULT false,
 requiere_consentimiento boolean NOT NULL DEFAULT true,
 orden int NOT NULL CHECK(orden>0),
 PRIMARY KEY(id_aviso,id_finalidad),
 UNIQUE(id_aviso,orden)
);
CREATE TABLE aviso_presentacion (
 id_presentacion uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_aviso uuid NOT NULL REFERENCES aviso_privacidad(id_aviso) ON DELETE RESTRICT,
 id_usuario uuid REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 id_sesion_registro uuid NOT NULL UNIQUE,
 fecha_presentacion timestamptz NOT NULL DEFAULT clock_timestamp(),
 direccion_ip inet,
 fecha_redaccion_ip timestamptz,
 user_agent text,
 canal varchar(8) NOT NULL CHECK(canal IN ('WEB','APP')),
 UNIQUE(id_presentacion,id_aviso),
 CONSTRAINT ck_presentacion_ip_redaccion CHECK ((direccion_ip IS NOT NULL AND fecha_redaccion_ip IS NULL) OR (direccion_ip IS NULL AND fecha_redaccion_ip IS NOT NULL))
);
CREATE TABLE consentimiento (
 id_consentimiento uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_presentacion uuid NOT NULL,
 id_aviso uuid NOT NULL,
 id_usuario uuid REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 tipo_evento varchar(12) NOT NULL CHECK(tipo_evento IN ('DECISION','REVOCACION')),
 fecha_evento timestamptz NOT NULL DEFAULT clock_timestamp(),
 hash_evidencia char(64) CHECK(hash_evidencia IS NULL OR hash_evidencia ~ '^[0-9a-fA-F]{64}$'),
 CONSTRAINT fk_consentimiento_aviso_mostrado FOREIGN KEY(id_presentacion,id_aviso)
   REFERENCES aviso_presentacion(id_presentacion,id_aviso) ON DELETE RESTRICT,
 UNIQUE(id_consentimiento,id_aviso)
);
CREATE TABLE consentimiento_finalidad (
 id_consentimiento uuid NOT NULL,
 id_aviso uuid NOT NULL,
 id_finalidad uuid NOT NULL,
 autorizado boolean NOT NULL,
 fecha_decision timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(id_consentimiento,id_finalidad),
 CONSTRAINT fk_cf_consentimiento_aviso FOREIGN KEY(id_consentimiento,id_aviso)
   REFERENCES consentimiento(id_consentimiento,id_aviso) ON DELETE RESTRICT,
 CONSTRAINT fk_cf_aviso_finalidad FOREIGN KEY(id_aviso,id_finalidad)
   REFERENCES aviso_finalidad(id_aviso,id_finalidad) ON DELETE RESTRICT
);
CREATE TABLE solicitud_privacidad (
 id_solicitud uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_usuario uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE RESTRICT,
 tipo varchar(16) NOT NULL CHECK(tipo IN ('ACCESO','RECTIFICACION','CANCELACION','OPOSICION')),
 descripcion text,
 estado varchar(14) NOT NULL DEFAULT 'PENDIENTE' CHECK(estado IN ('PENDIENTE','EN_REVISION','RESUELTA','RECHAZADA')),
 fecha_solicitud timestamptz NOT NULL DEFAULT clock_timestamp(),
 fecha_resolucion timestamptz,
 atendido_por uuid REFERENCES usuario(id_usuario) ON DELETE SET NULL,
 observacion_resolucion text,
 CHECK(fecha_resolucion IS NULL OR fecha_resolucion>=fecha_solicitud)
);

-- SEGURIDAD (1)
CREATE TABLE auditoria (
 id_auditoria uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 id_usuario_actor uuid REFERENCES usuario(id_usuario) ON DELETE SET NULL,
 accion varchar(80) NOT NULL,
 tipo_entidad varchar(80) NOT NULL,
 id_objeto uuid,
 fecha_evento timestamptz NOT NULL DEFAULT clock_timestamp(),
 resultado varchar(20) NOT NULL CHECK(resultado IN ('EXITO','FALLO','DENEGADO')),
 datos_contexto jsonb
);

-- INDICES DE CONSULTA REPRESENTATIVOS (no duplicar PK/UQ automaticos)
CREATE INDEX ix_leccion_modulo ON leccion(id_modulo);
CREATE INDEX ix_leccion_version_leccion ON leccion_version(id_leccion);
CREATE INDEX ix_avance_version ON avance_leccion(id_leccion_version);
CREATE INDEX ix_dilema_modulo ON dilema(id_modulo);
CREATE INDEX ix_nodo_version ON nodo_dilema(id_dilema_version);
CREATE INDEX ix_opcion_destino ON opcion_decision(id_nodo_destino,id_dilema_version);
CREATE INDEX ix_sesion_usuario_fecha ON sesion_dilema(id_usuario,fecha_inicio DESC);
CREATE INDEX ix_decision_sesion ON decision_usuario_dilema(id_sesion_dilema);
CREATE INDEX ix_evaluacion_modulo ON evaluacion(id_modulo);
CREATE INDEX ix_pregunta_version ON pregunta(id_evaluacion_version);
CREATE INDEX ix_intento_usuario_fecha ON intento_evaluacion(id_usuario,fecha_inicio DESC);
CREATE INDEX ix_respuesta_intento ON respuesta_intento(id_intento);
CREATE INDEX ix_aviso_finalidad_finalidad ON aviso_finalidad(id_finalidad);
CREATE INDEX ix_presentacion_usuario ON aviso_presentacion(id_usuario);
CREATE INDEX ix_consentimiento_usuario_fecha ON consentimiento(id_usuario,fecha_evento DESC);
CREATE INDEX ix_cf_finalidad ON consentimiento_finalidad(id_finalidad);
CREATE INDEX ix_solicitud_usuario_fecha ON solicitud_privacidad(id_usuario,fecha_solicitud DESC);
CREATE INDEX ix_auditoria_fecha ON auditoria(fecha_evento DESC);
CREATE INDEX ix_auditoria_actor_fecha ON auditoria(id_usuario_actor,fecha_evento DESC);
COMMIT;
