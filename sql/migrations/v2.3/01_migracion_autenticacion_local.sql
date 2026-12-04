-- Migración v2.3: autenticación local con correo y contraseña.
--
-- Sustituye la dependencia de Auth0 por credenciales propias. El hash se
-- calcula en el backend (bcrypt) y nunca se expone en respuestas ni en logs.
-- La columna es nullable a propósito: las cuentas históricas creadas como
-- autoras de contenido no tienen credencial local y no pueden iniciar sesión.
--
BEGIN;
SET LOCAL search_path = lawware, pg_catalog;

ALTER TABLE usuario
  ADD COLUMN IF NOT EXISTS password_hash varchar(255),
  ADD COLUMN IF NOT EXISTS password_updated_at timestamptz;

COMMENT ON COLUMN usuario.password_hash IS
  'Hash bcrypt de la contraseña local. NULL = cuenta sin credencial local.';
COMMENT ON COLUMN usuario.password_updated_at IS
  'Momento de la última actualización de la contraseña local.';

ALTER TABLE usuario DROP CONSTRAINT IF EXISTS ck_usuario_autenticado;
ALTER TABLE usuario ADD CONSTRAINT ck_usuario_autenticado
  CHECK (estado <> 'ACTIVO' OR password_hash IS NOT NULL OR auth0_id IS NOT NULL);

REVOKE SELECT ON usuario FROM lawware_admin_service;
GRANT SELECT(id_usuario, auth0_id, nombres, apellidos, correo, estado, tipo_usuario,
  fecha_registro, fecha_activacion, fecha_actualizacion, ultimo_acceso_exitoso_en)
  ON usuario TO lawware_admin_service;
GRANT SELECT(ultimo_acceso_exitoso_en) ON usuario TO lawware_app;
GRANT UPDATE(password_hash, password_updated_at) ON usuario TO lawware_auth_service;

CREATE TABLE IF NOT EXISTS sesion_auth (
  hash_token char(64) PRIMARY KEY CHECK (hash_token ~ '^[a-f0-9]{64}$'),
  id_usuario uuid NOT NULL REFERENCES usuario(id_usuario) ON DELETE CASCADE,
  creada_en timestamptz NOT NULL DEFAULT clock_timestamp(),
  expira_en timestamptz NOT NULL,
  CHECK (expira_en > creada_en)
);
CREATE INDEX IF NOT EXISTS ix_sesion_auth_usuario ON sesion_auth(id_usuario);
CREATE INDEX IF NOT EXISTS ix_sesion_auth_expiracion ON sesion_auth(expira_en);
REVOKE ALL ON sesion_auth FROM PUBLIC;
GRANT SELECT, INSERT, DELETE ON sesion_auth TO lawware_auth_service;
GRANT SELECT ON rol, permiso, usuario_rol, rol_permiso TO lawware_auth_service;
COMMIT;
