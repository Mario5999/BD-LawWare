-- Fixture sintetico propio para concurrencia; confirma en BD desechable.
-- LawWare v2.1 - tests de integridad de privacidad y auditoria.
-- Ejecutar solo en BD DE DESARROLLO y COMO owner/migrador, tras 00/01/02 de v2 + v2.1.
-- psql -v ON_ERROR_STOP=1 -f 02_pruebas_adversariales_trazabilidad_v2_1.sql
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
VALUES ('91000000-0000-4000-8000-000000000001','v2.1-prueba','SIMPLIFICADO',
        'Aviso de prueba v2.1, no publicar a usuarios reales',
        encode(sha256(convert_to('Aviso de prueba v2.1, no publicar a usuarios reales','UTF8')),'hex'),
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

COMMIT;
