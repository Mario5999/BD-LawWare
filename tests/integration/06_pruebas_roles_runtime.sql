-- LawWare v2.2 - tests de integridad de privacidad y auditoria.
-- Ejecutar solo en BD DE DESARROLLO y COMO owner/migrador, tras 00/01/02 de v2 + v2.1 + v2.2.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL search_path=lawware,pg_catalog;
SELECT set_config('app.request_id','bb000000-0000-4000-8000-000000000001',true);
SELECT set_config('app.correlation_id','aa000000-0000-4000-8000-000000000001',true);
SELECT set_config('app.service','lawware-integration-tests',true);

INSERT INTO usuario(id_usuario,auth0_id,nombres,apellidos,correo,tipo_usuario,estado) VALUES
('90000000-0000-4000-8000-000000000001','auth0|trazabilidad-test-1','Usuario','Prueba','test-trazabilidad-1@example.invalid','MAESTRO','PENDIENTE_REGISTRO'),
('90000000-0000-4000-8000-000000000002','auth0|trazabilidad-test-2','Segundo','Usuario','test-trazabilidad-2@example.invalid','ESTUDIANTE','PENDIENTE_REGISTRO');

INSERT INTO aviso_privacidad(id_aviso,version,tipo_aviso,contenido,hash_contenido,estado,creado_por)
VALUES ('91000000-0000-4000-8000-000000000001','v2.2-prueba','SIMPLIFICADO',
        'Aviso de prueba v2.2, no publicar a usuarios reales',
        encode(sha256(convert_to('Aviso de prueba v2.2, no publicar a usuarios reales','UTF8')),'hex'),
        'BORRADOR','90000000-0000-4000-8000-000000000001');

INSERT INTO finalidad_tratamiento(id_finalidad,codigo,nombre,descripcion) VALUES
('92000000-0000-4000-8000-000000000001','TEST_V21_OPCIONAL_1','Prueba opt-in 1','Finalidad 1'),
('92000000-0000-4000-8000-000000000002','TEST_V21_OPCIONAL_2','Prueba opt-in 2','Finalidad 2');
INSERT INTO aviso_finalidad(id_aviso,id_finalidad,requiere_consentimiento,es_necesaria_servicio,orden) VALUES
('91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001',true,false,1),
('91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000002',true,false,2);
UPDATE aviso_privacidad SET estado='VIGENTE',fecha_publicacion=clock_timestamp()
WHERE id_aviso='91000000-0000-4000-8000-000000000001';

INSERT INTO lawware.aviso_privacidad(id_aviso,version,tipo_aviso,contenido,hash_contenido,creado_por)
VALUES ('91000000-0000-4000-8000-000000000002','v-otro','CORTO','otro aviso ficticio',encode(sha256(convert_to('otro aviso ficticio','UTF8')),'hex'),'90000000-0000-4000-8000-000000000001');
INSERT INTO lawware.finalidad_tratamiento(id_finalidad,codigo,nombre,descripcion) VALUES ('92000000-0000-4000-8000-000000000003','OTRA','otra','ficticia');
INSERT INTO lawware.aviso_finalidad(id_aviso,id_finalidad,orden) VALUES ('91000000-0000-4000-8000-000000000002','92000000-0000-4000-8000-000000000003',1);
SET LOCAL ROLE lawware_privacy_service;

-- PRERREGISTRO: el token va en cookie segura generada en backend;
-- el servidor guarda SOLO su hash y el id de correlacion.
INSERT INTO aviso_presentacion
 (id_presentacion,id_aviso,id_usuario,id_sesion_registro,direccion_ip,canal,id_correlacion,hash_token_vinculacion)
VALUES
 ('93000000-0000-4000-8000-000000000001',
  '91000000-0000-4000-8000-000000000001',NULL,
  '93000000-0000-4000-8000-000000000002','192.0.2.10','WEB',
  'aa000000-0000-4000-8000-000000000001',
  encode(sha256(convert_to('SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_O_MAS','UTF8')),'hex'));

INSERT INTO consentimiento
 (id_consentimiento,id_presentacion,id_aviso,id_usuario,tipo_evento,mecanismo)
VALUES
 ('94000000-0000-4000-8000-000000000001',
  '93000000-0000-4000-8000-000000000001',
  '91000000-0000-4000-8000-000000000001',NULL,'DECISION','CASILLA_EXPLICITA');

-- Se guardan ACEPTACION y RECHAZO: nunca casillas preseleccionadas por default.
INSERT INTO consentimiento_finalidad(id_consentimiento,id_aviso,id_finalidad,autorizado) VALUES
('94000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001',
 '92000000-0000-4000-8000-000000000001',true),
('94000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001',
 '92000000-0000-4000-8000-000000000002',false);
SELECT lawware.fn_sellar_evento_consentimiento('94000000-0000-4000-8000-000000000001', 'SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_O_MAS');


DO $$ BEGIN
 BEGIN
  INSERT INTO lawware.aviso_presentacion(id_aviso,id_sesion_registro,direccion_ip,canal,hash_token_vinculacion)
  VALUES ('91000000-0000-4000-8000-000000000099',gen_random_uuid(),'192.0.2.13','WEB',repeat('a',64));
  RAISE EXCEPTION 'FAIL aviso inexistente';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Solo puede presentarse aviso vigente%' THEN RAISE; END IF;
 END;
 BEGIN
  INSERT INTO lawware.consentimiento_finalidad(id_consentimiento,id_aviso,id_finalidad,autorizado)
  VALUES ('94000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000003',true);
  RAISE EXCEPTION 'FAIL finalidad de otro aviso';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'No pueden modificarse finalidades de un evento sellado%' THEN RAISE; END IF;
 END;
END $$;
-- El servicio comprueba titular y token en una transaccion de prueba.
SELECT set_config('app.user_id','90000000-0000-4000-8000-000000000001',true);
DO $$ BEGIN
 BEGIN
  PERFORM lawware.fn_vincular_prerregistro('93000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000002','SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_O_MAS');
  RAISE EXCEPTION 'FAIL vinculacion a otro titular';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM NOT LIKE 'La identidad Auth0 validada%' THEN RAISE; END IF;
 END;
END $$;
SELECT lawware.fn_vincular_prerregistro('93000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_O_MAS');
DO $$ BEGIN
 BEGIN
  INSERT INTO lawware.aviso_presentacion(id_aviso,id_usuario,id_sesion_registro,direccion_ip,canal,hash_token_vinculacion)
  VALUES ('91000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000002',gen_random_uuid(),'192.0.2.14','WEB',repeat('f',64));
  RAISE EXCEPTION 'FAIL apropiacion presentacion';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'La presentacion autenticada requiere%' THEN RAISE; END IF;
 END;
END $$;
-- No se debe devolver un sello para un evento incompleto.
DO $$ BEGIN
 BEGIN
  INSERT INTO lawware.aviso_presentacion(id_presentacion,id_aviso,id_usuario,id_sesion_registro,direccion_ip,canal,id_correlacion,hash_token_vinculacion)
  VALUES ('93000000-0000-4000-8000-000000000088','91000000-0000-4000-8000-000000000001',NULL,'93000000-0000-4000-8000-000000000087','192.0.2.12','WEB','aa000000-0000-4000-8000-000000000001',encode(sha256(convert_to('SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_O_MAS_OTRO','UTF8')),'hex'));
  INSERT INTO lawware.consentimiento(id_consentimiento,id_presentacion,id_aviso,tipo_evento,mecanismo)
  VALUES ('94000000-0000-4000-8000-000000000088','93000000-0000-4000-8000-000000000088','91000000-0000-4000-8000-000000000001','DECISION','CASILLA_EXPLICITA');
  BEGIN
   INSERT INTO lawware.consentimiento_finalidad(id_consentimiento,id_aviso,id_finalidad,autorizado)
   VALUES ('94000000-0000-4000-8000-000000000088','91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000003',true);
   RAISE EXCEPTION 'FAIL finalidad ajena';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Finalidad inexistente en aviso%' THEN RAISE; END IF;
  END;
  PERFORM lawware.fn_sellar_evento_consentimiento('94000000-0000-4000-8000-000000000088','SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_O_MAS_OTRO');
  RAISE EXCEPTION 'FAIL sello incompleto';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Evento incompleto%' THEN RAISE; END IF;
 END;
END $$;
-- Dos revocaciones no selladas de la misma finalidad en una transaccion.
DO $$ BEGIN
 BEGIN
  INSERT INTO lawware.consentimiento(id_consentimiento,id_presentacion,id_aviso,id_usuario,tipo_evento,id_evento_origen,mecanismo) VALUES
  ('94000000-0000-4000-8000-000000000021','93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','REVOCACION','94000000-0000-4000-8000-000000000001','PANEL_PRIVACIDAD'),
  ('94000000-0000-4000-8000-000000000022','93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001','REVOCACION','94000000-0000-4000-8000-000000000001','PANEL_PRIVACIDAD');
  INSERT INTO lawware.consentimiento_finalidad(id_consentimiento,id_aviso,id_finalidad,autorizado) VALUES
  ('94000000-0000-4000-8000-000000000021','91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001',false),
  ('94000000-0000-4000-8000-000000000022','91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001',false);
  RAISE EXCEPTION 'FAIL doble revocacion en una transaccion';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'La finalidad ya fue revocada%' THEN RAISE; END IF;
 END;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
RESET ROLE;
INSERT INTO lawware.solicitud_privacidad(id_usuario,tipo,descripcion) VALUES
('90000000-0000-4000-8000-000000000001','ACCESO','ficticia A'),
('90000000-0000-4000-8000-000000000002','ACCESO','ficticia B');
SET LOCAL ROLE lawware_app;
DO $$ BEGIN
 IF (SELECT count(*) FROM lawware.usuario)<>1 OR (SELECT count(*) FROM lawware.solicitud_privacidad)<>1 OR (SELECT count(*) FROM lawware.consentimiento)<>1 OR (SELECT count(*) FROM lawware.consentimiento_finalidad)<>2 THEN RAISE EXCEPTION 'FAIL RLS A'; END IF;
 BEGIN
  INSERT INTO lawware.solicitud_privacidad(id_usuario,tipo) VALUES ('90000000-0000-4000-8000-000000000002','ACCESO');
  RAISE EXCEPTION 'FAIL insertar solicitud ajena';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM * FROM lawware.auditoria;
  RAISE EXCEPTION 'FAIL lectura de auditoria';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
SELECT set_config('app.user_id','90000000-0000-4000-8000-000000000002',true);
DO $$ BEGIN
 IF (SELECT count(*) FROM lawware.usuario)<>1 OR (SELECT count(*) FROM lawware.solicitud_privacidad)<>1 OR (SELECT count(*) FROM lawware.consentimiento)<>0 OR (SELECT count(*) FROM lawware.consentimiento_finalidad)<>0 THEN RAISE EXCEPTION 'FAIL RLS B'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF has_table_privilege('lawware_app','lawware.auditoria','INSERT,UPDATE,DELETE') OR
    has_table_privilege('lawware_audit_writer','lawware.auditoria','INSERT,UPDATE,DELETE') OR
    (SELECT rolbypassrls OR rolsuper OR rolcreaterole OR rolcreatedb FROM pg_roles WHERE rolname='lawware_app') OR
    (SELECT tableowner='lawware_app' FROM pg_tables WHERE schemaname='lawware' AND tablename='usuario') THEN
   RAISE EXCEPTION 'FAIL privilegios runtime';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM lawware.auditoria WHERE tipo_entidad='consentimiento' AND id_correlacion='aa000000-0000-4000-8000-000000000001' AND id_peticion='bb000000-0000-4000-8000-000000000001' AND servicio_origen='lawware-integration-tests') THEN
   RAISE EXCEPTION 'FAIL contexto de auditoria';
 END IF;
 RAISE NOTICE 'OK runtime: privacidad, RLS A/B, permisos y contexto';
END $$;
-- Cambios administrativos y de publicacion quedan en auditoria solo al confirmar.
SELECT set_config('app.user_id','90000000-0000-4000-8000-000000000001',true);
SET LOCAL ROLE lawware_admin_service;
INSERT INTO lawware.rol(id_rol,codigo,nombre,descripcion) VALUES ('99000000-0000-4000-8000-000000000001','TEST','rol ficticio','prueba');
INSERT INTO lawware.permiso(id_permiso,codigo,nombre,descripcion) VALUES ('99000000-0000-4000-8000-000000000002','TEST','permiso ficticio','prueba');
INSERT INTO lawware.rol_permiso(id_rol,id_permiso) VALUES ('99000000-0000-4000-8000-000000000001','99000000-0000-4000-8000-000000000002');
INSERT INTO lawware.usuario_rol(id_usuario,id_rol,asignado_por) VALUES ('90000000-0000-4000-8000-000000000002','99000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001');
RESET ROLE;
SET LOCAL ROLE lawware_editor_service;
INSERT INTO lawware.modulo(id_modulo,titulo,descripcion,nivel,orden,creado_por,audiencia)
VALUES ('99000000-0000-4000-8000-000000000003','ficticio','prueba','BASICO',1,
        '90000000-0000-4000-8000-000000000001','PUBLICO_GENERAL');
UPDATE lawware.modulo SET estado='PUBLICADO' WHERE id_modulo='99000000-0000-4000-8000-000000000003';
UPDATE lawware.modulo SET estado='INACTIVO' WHERE id_modulo='99000000-0000-4000-8000-000000000003';
RESET ROLE;
DO $$ DECLARE n int; BEGIN
 IF (SELECT count(*) FROM lawware.auditoria WHERE tipo_entidad IN ('rol','permiso') AND id_usuario_actor='90000000-0000-4000-8000-000000000001')<>2 THEN RAISE EXCEPTION 'FAIL auditoria definiciones RBAC'; END IF;
 IF NOT EXISTS (SELECT 1 FROM lawware.auditoria WHERE tipo_entidad='aviso_finalidad') OR NOT EXISTS (SELECT 1 FROM lawware.auditoria WHERE tipo_entidad='finalidad_tratamiento') THEN RAISE EXCEPTION 'FAIL auditoria finalidades'; END IF;
 IF (SELECT count(*) FROM lawware.auditoria WHERE tipo_entidad IN ('usuario_rol','rol_permiso') AND id_usuario_actor='90000000-0000-4000-8000-000000000001')<>2 THEN RAISE EXCEPTION 'FAIL auditoria RBAC'; END IF;
 IF (SELECT count(*) FROM lawware.auditoria WHERE tipo_entidad='modulo' AND id_objeto='99000000-0000-4000-8000-000000000003' AND estado_nuevo IN ('PUBLICADO','INACTIVO'))<>2 THEN RAISE EXCEPTION 'FAIL auditoria publicacion/retiro'; END IF;
 IF EXISTS (SELECT 1 FROM lawware.auditoria WHERE to_jsonb(auditoria)::text LIKE '%SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_O_MAS%') THEN RAISE EXCEPTION 'FAIL token en auditoria'; END IF;
 SELECT count(*) INTO n FROM lawware.auditoria;
 BEGIN
  UPDATE lawware.modulo SET titulo='cambio revertido' WHERE id_modulo='99000000-0000-4000-8000-000000000003';
  RAISE EXCEPTION 'Reversion deliberada';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Reversion deliberada' THEN RAISE; END IF;
 END;
 IF (SELECT count(*) FROM lawware.auditoria)<>n THEN RAISE EXCEPTION 'FAIL auditoria de rollback'; END IF;
 RAISE NOTICE 'OK auditoria RBAC, publicacion, retirada y rollback';
END $$;
ROLLBACK;

