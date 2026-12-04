-- LawWare v2.2 - tests de integridad de privacidad y auditoria.
-- Ejecutar solo en BD DE DESARROLLO y COMO owner/migrador, tras 00/01/02 de v2 + v2.1 + v2.2.
-- psql -v ON_ERROR_STOP=1 -f 02_pruebas_adversariales_trazabilidad_v2_2.sql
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
 IF NOT EXISTS (
   SELECT 1 FROM consentimiento c
   JOIN aviso_presentacion p USING(id_presentacion)
   WHERE c.id_consentimiento='94000000-0000-4000-8000-000000000001'
     AND c.fecha_evento>=p.fecha_presentacion
     AND c.hash_evidencia IS NOT NULL
     AND lower(btrim(c.hash_evidencia))=lawware.fn_hash_evidencia_calculado(c.id_consentimiento)
     AND c.id_correlacion=p.id_correlacion
 ) THEN RAISE EXCEPTION 'FAIL P01: cadena de evidencia'; END IF;
 RAISE NOTICE 'OK P01: aviso -> evento -> finalidades -> hash -> correlacion';
END $$;

SELECT set_config('app.user_id','90000000-0000-4000-8000-000000000001',true);

-- El token incorrecto debe fallar sin vincular la presentacion.
DO $$ BEGIN
 BEGIN
  PERFORM lawware.fn_vincular_prerregistro('93000000-0000-4000-8000-000000000001',
       '90000000-0000-4000-8000-000000000001','TOKEN_INCORRECTO_DE_LONGITUD_SUFICIENTE');
  RAISE EXCEPTION 'FAIL N01: token falso aceptado';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM LIKE 'Prerregistro inexistente%' THEN
    RAISE NOTICE 'OK N01: no se vincula prerregistro con token incorrecto';
  ELSE RAISE; END IF;
 END;
END $$;

SELECT set_config('app.user_id','90000000-0000-4000-8000-000000000001',true);
SELECT lawware.fn_vincular_prerregistro(
 '93000000-0000-4000-8000-000000000001',
 '90000000-0000-4000-8000-000000000001',
 'SOLO_PRUEBA_TOKEN_LARGO_32_BYTES_O_MAS');

DO $$ BEGIN
 IF NOT EXISTS (
 SELECT 1 FROM aviso_presentacion p JOIN consentimiento c USING(id_presentacion)
 WHERE p.id_presentacion='93000000-0000-4000-8000-000000000001'
 AND p.id_usuario='90000000-0000-4000-8000-000000000001'
 AND c.id_usuario=p.id_usuario
 ) THEN RAISE EXCEPTION 'FAIL P02: enlace del prerregistro'; END IF;
 RAISE NOTICE 'OK P02: presentacion y evento pertenecen al mismo usuario';
END $$;

-- Revocacion PARCIAL de la finalidad previamente autorizada.
INSERT INTO consentimiento
(id_consentimiento,id_presentacion,id_aviso,id_usuario,tipo_evento,id_evento_origen,mecanismo)
VALUES
('94000000-0000-4000-8000-000000000002',
 '93000000-0000-4000-8000-000000000001',
 '91000000-0000-4000-8000-000000000001',
 '90000000-0000-4000-8000-000000000001',
 'REVOCACION','94000000-0000-4000-8000-000000000001','PANEL_PRIVACIDAD');
INSERT INTO consentimiento_finalidad(id_consentimiento,id_aviso,id_finalidad,autorizado)
VALUES('94000000-0000-4000-8000-000000000002',
       '91000000-0000-4000-8000-000000000001',
       '92000000-0000-4000-8000-000000000001',false);
SELECT lawware.fn_sellar_evento_consentimiento('94000000-0000-4000-8000-000000000002', NULL);
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM consentimiento
 WHERE id_consentimiento='94000000-0000-4000-8000-000000000002'
 AND tipo_evento='REVOCACION'
 AND id_evento_origen='94000000-0000-4000-8000-000000000001'
 AND hash_evidencia IS NOT NULL)
 THEN RAISE EXCEPTION 'FAIL P03: revocacion'; END IF;
 RAISE NOTICE 'OK P03: revocacion parcial con enlace al evento original';
END $$;

DO $$ BEGIN
 BEGIN
  INSERT INTO consentimiento
  (id_consentimiento,id_presentacion,id_aviso,id_usuario,tipo_evento,id_evento_origen,mecanismo)
  VALUES('94000000-0000-4000-8000-000000000003',
  '93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001',
  '90000000-0000-4000-8000-000000000001','REVOCACION',
  '94000000-0000-4000-8000-000000000001','PANEL_PRIVACIDAD');
  INSERT INTO consentimiento_finalidad(id_consentimiento,id_aviso,id_finalidad,autorizado)
  VALUES('94000000-0000-4000-8000-000000000003',
  '91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001',false);
  RAISE EXCEPTION 'FAIL N02: revocacion duplicada';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM LIKE 'La finalidad ya fue revocada%' THEN
   RAISE NOTICE 'OK N02: revocacion duplicada rechazada';
  ELSE RAISE; END IF;
 END;
END $$;

DO $$ BEGIN
 BEGIN
  UPDATE consentimiento SET hash_evidencia=repeat('a',64)
  WHERE id_consentimiento='94000000-0000-4000-8000-000000000001';
  RAISE EXCEPTION 'FAIL N03: modificar sello';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM LIKE 'Evento de consentimiento inmutable%' THEN
   RAISE NOTICE 'OK N03: sello historico inmutable';
  ELSE RAISE; END IF;
 END;
END $$;

DO $$ BEGIN
 BEGIN
  UPDATE auditoria SET resultado='DENEGADO' WHERE id_auditoria=(SELECT id_auditoria FROM auditoria LIMIT 1);
  RAISE EXCEPTION 'FAIL N04: UPDATE auditoria permitido';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM LIKE 'Evidencia historica%' THEN
   RAISE NOTICE 'OK N04: auditoria append-only';
  ELSE RAISE; END IF;
 END;
END $$;

DO $$ DECLARE v_n integer; BEGIN
 SELECT count(*) INTO v_n FROM auditoria
 WHERE id_correlacion='aa000000-0000-4000-8000-000000000001'
   AND tipo_entidad IN ('aviso_presentacion','consentimiento','consentimiento_finalidad');
 IF v_n < 5 THEN RAISE EXCEPTION 'FAIL P04: auditoria incompleta (% eventos)',v_n; END IF;
 RAISE NOTICE 'OK P04: auditoria correlacionada con % eventos',v_n;
END $$;

DO $$ BEGIN
 BEGIN
  INSERT INTO aviso_privacidad(version,tipo_aviso,contenido,hash_contenido,creado_por)
  VALUES ('TEST_HASH_FALSO','INTEGRAL','contenido con hash incorrecto',repeat('0',64),
  '90000000-0000-4000-8000-000000000001');
  RAISE EXCEPTION 'FAIL N05: falso hash de aviso aceptado';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM LIKE 'hash_contenido no coincide%' THEN
   RAISE NOTICE 'OK N05: hash de aviso incorrecto rechazado';
  ELSE RAISE; END IF;
 END;
END $$;

INSERT INTO aviso_presentacion
 (id_presentacion,id_aviso,id_usuario,id_sesion_registro,direccion_ip,canal,id_correlacion,hash_token_vinculacion)
VALUES ('93000000-0000-4000-8000-000000000099','91000000-0000-4000-8000-000000000001',
 '90000000-0000-4000-8000-000000000001','93000000-0000-4000-8000-000000000098','192.0.2.11','WEB',
 'aa000000-0000-4000-8000-000000000001',encode(sha256(convert_to('OTRO_TOKEN_FICTICIO_DE_LONGITUD_SUFICIENTE','UTF8')),'hex'));

-- El evento debe estar sellado y contener TODAS las elecciones a COMMIT.
-- Crear evento sin finalidades dentro de un sub-bloque y forzar la comprobacion diferida.
DO $$ BEGIN
 BEGIN
  INSERT INTO consentimiento
  (id_consentimiento,id_presentacion,id_aviso,id_usuario,tipo_evento,mecanismo)
  VALUES('94000000-0000-4000-8000-000000000099',
  '93000000-0000-4000-8000-000000000099',
  '91000000-0000-4000-8000-000000000001',
  '90000000-0000-4000-8000-000000000001','DECISION','SELECCION_CONFIGURACION');
  SET CONSTRAINTS tr_consentimiento_completo IMMEDIATE;
  RAISE EXCEPTION 'FAIL N06: evento incompleto aceptado';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM LIKE 'Evento incompleto%' THEN
   RAISE NOTICE 'OK N06: evento incompleto bloqueado';
  ELSE RAISE; END IF;
 END;
END $$;

-- Una misma presentacion solo permite una DECISION: para volver a consentir
-- debe existir una presentacion nueva del aviso.
DO $$ BEGIN
 BEGIN
  INSERT INTO consentimiento
  (id_consentimiento,id_presentacion,id_aviso,id_usuario,tipo_evento,mecanismo)
  VALUES('94000000-0000-4000-8000-000000000098',
  '93000000-0000-4000-8000-000000000001',
  '91000000-0000-4000-8000-000000000001',
  '90000000-0000-4000-8000-000000000001',
  'DECISION','CASILLA_EXPLICITA');
  RAISE EXCEPTION 'FAIL N07: decision duplicada';
 EXCEPTION WHEN unique_violation THEN
  RAISE NOTICE 'OK N07: una decision por presentacion';
 END;
END $$;

-- No se puede revocar una finalidad originalmente rechazada.
DO $$ BEGIN
 BEGIN
  INSERT INTO consentimiento
  (id_consentimiento,id_presentacion,id_aviso,id_usuario,tipo_evento,id_evento_origen,mecanismo)
  VALUES('94000000-0000-4000-8000-000000000097',
  '93000000-0000-4000-8000-000000000001',
  '91000000-0000-4000-8000-000000000001',
  '90000000-0000-4000-8000-000000000001',
  'REVOCACION','94000000-0000-4000-8000-000000000001','PANEL_PRIVACIDAD');
  INSERT INTO consentimiento_finalidad(id_consentimiento,id_aviso,id_finalidad,autorizado)
  VALUES('94000000-0000-4000-8000-000000000097',
  '91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000002',false);
  RAISE EXCEPTION 'FAIL N08: revocacion de finalidad no autorizada';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM LIKE 'No se puede revocar una finalidad no autorizada%' THEN
    RAISE NOTICE 'OK N08: no se revoca una finalidad originalmente rechazada';
  ELSE RAISE; END IF;
 END;
END $$;

-- No registrar datos sensibles dentro de datos_contexto.
DO $$ BEGIN
 BEGIN
  INSERT INTO auditoria(accion,tipo_entidad,resultado,datos_contexto)
  VALUES('TEST','integridad','EXITO',jsonb_build_object('password','SECRETO_FICTICIO'));
  RAISE EXCEPTION 'FAIL N09: contexto PII sin restriccion';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM LIKE 'datos_contexto incluye clave no permitida%' THEN
    RAISE NOTICE 'OK N09: contexto de auditoria limitado por allowlist';
  ELSE RAISE; END IF;
 END;
END $$;

-- La transaccion termina sin modificar los datos reales.
SELECT 'Pruebas v2.2 completadas (sin COMMIT de fixtures)' AS resultado;
ROLLBACK;
