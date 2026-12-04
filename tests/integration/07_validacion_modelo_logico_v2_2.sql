-- Pruebas sinteticas de los requisitos incorporados en LawWare v2.2.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL search_path = lawware, pg_catalog;
SELECT set_config('app.user_id','a1000000-0000-4000-8000-000000000001',true);
SELECT set_config('app.request_id','a1100000-0000-4000-8000-000000000001',true);
SELECT set_config('app.correlation_id','a1200000-0000-4000-8000-000000000001',true);
SELECT set_config('app.service','lawware-model-v22-tests',true);

INSERT INTO usuario(id_usuario,auth0_id,nombres,apellidos,correo,tipo_usuario,estado) VALUES
('a1000000-0000-4000-8000-000000000001','auth0|teacher-test','Docente','Ficticio','teacher@example.invalid','MAESTRO','PENDIENTE_REGISTRO'),
('a1000000-0000-4000-8000-000000000002','auth0|student-test','Estudiante','Ficticio','student@example.invalid','ESTUDIANTE','PENDIENTE_REGISTRO'),
('a1000000-0000-4000-8000-000000000003','auth0|public-test','Publico','Ficticio','public@example.invalid','PUBLICO_GENERAL','PENDIENTE_REGISTRO'),
('a1000000-0000-4000-8000-000000000005','auth0|student-missing-profile','Estudiante','Incompleto','student-missing@example.invalid','ESTUDIANTE','PENDIENTE_REGISTRO');

INSERT INTO perfil_usuario(id_usuario,institucion_educativa,matricula,foto_perfil_ref) VALUES
('a1000000-0000-4000-8000-000000000001','Institucion sintetica',NULL,NULL),
('a1000000-0000-4000-8000-000000000002','Institucion sintetica','MAT-0001','https://media.example.invalid/profile/student-1'),
('a1000000-0000-4000-8000-000000000003',NULL,NULL,NULL);

INSERT INTO aviso_privacidad(id_aviso,version,tipo_aviso,contenido,hash_contenido,estado,creado_por)
VALUES ('a9000000-0000-4000-8000-000000000001','test-v22','SIMPLIFICADO',
        'Aviso sintetico de prueba',
        encode(sha256(convert_to('Aviso sintetico de prueba','UTF8')),'hex'),'BORRADOR',
        'a1000000-0000-4000-8000-000000000001');
UPDATE aviso_privacidad
SET estado='VIGENTE',fecha_publicacion=clock_timestamp(),fecha_vigencia=clock_timestamp()
WHERE id_aviso='a9000000-0000-4000-8000-000000000001';

INSERT INTO terminos_condiciones_version(
  id_terminos_version,version,titulo,contenido,hash_contenido,estado,creado_por
) VALUES (
  'aa000000-0000-4000-8000-000000000001','test-v22','Terminos sinteticos',
  'Texto sintetico de terminos',repeat('0',64),'BORRADOR',
  'a1000000-0000-4000-8000-000000000001'
);
UPDATE terminos_condiciones_version
SET estado='VIGENTE'
WHERE id_terminos_version='aa000000-0000-4000-8000-000000000001';

INSERT INTO aceptacion_aviso_privacidad(id_usuario,id_aviso) VALUES
('a1000000-0000-4000-8000-000000000001','a9000000-0000-4000-8000-000000000001'),
('a1000000-0000-4000-8000-000000000002','a9000000-0000-4000-8000-000000000001'),
('a1000000-0000-4000-8000-000000000003','a9000000-0000-4000-8000-000000000001');
INSERT INTO aceptacion_terminos_condiciones(id_usuario,id_terminos_version) VALUES
('a1000000-0000-4000-8000-000000000001','aa000000-0000-4000-8000-000000000001'),
('a1000000-0000-4000-8000-000000000002','aa000000-0000-4000-8000-000000000001'),
('a1000000-0000-4000-8000-000000000003','aa000000-0000-4000-8000-000000000001');

UPDATE usuario SET estado='ACTIVO',fecha_activacion=clock_timestamp()
WHERE id_usuario IN (
  'a1000000-0000-4000-8000-000000000001',
  'a1000000-0000-4000-8000-000000000002',
  'a1000000-0000-4000-8000-000000000003'
);

DO $$
BEGIN
  BEGIN
    UPDATE perfil_usuario SET institucion_educativa='Institucion no permitida'
    WHERE id_usuario='a1000000-0000-4000-8000-000000000003';
    RAISE EXCEPTION 'FALLO: publico general admitio institucion';
  EXCEPTION WHEN check_violation THEN
    IF SQLERRM NOT LIKE 'Publico general no admite%' THEN RAISE; END IF;
  END;
  BEGIN
    INSERT INTO perfil_usuario(id_usuario,institucion_educativa,matricula)
    VALUES ('a1000000-0000-4000-8000-000000000005','Institucion sintetica',NULL);
    RAISE EXCEPTION 'FALLO: estudiante sin matricula admitido';
  EXCEPTION WHEN check_violation THEN
    IF SQLERRM NOT LIKE 'Estudiante requiere institucion y matricula%' THEN RAISE; END IF;
  END;
END
$$;

DO $$
BEGIN
  BEGIN
    INSERT INTO usuario(id_usuario,auth0_id,nombres,apellidos,correo,tipo_usuario,estado)
    VALUES ('a1000000-0000-4000-8000-000000000004','auth0|missing-acceptance',
      'Cuenta','Incompleta','pending@example.invalid','PUBLICO_GENERAL','PENDIENTE_REGISTRO');
    INSERT INTO perfil_usuario(id_usuario) VALUES ('a1000000-0000-4000-8000-000000000004');
    UPDATE usuario SET estado='ACTIVO' WHERE id_usuario='a1000000-0000-4000-8000-000000000004';
    SET CONSTRAINTS ALL IMMEDIATE;
    RAISE EXCEPTION 'FALLO: cuenta activa sin aceptaciones';
  EXCEPTION WHEN check_violation THEN
    IF SQLERRM NOT LIKE 'Una cuenta activa requiere aceptacion%' THEN RAISE; END IF;
  END;
END
$$;

INSERT INTO usuario(id_usuario,auth0_id,nombres,apellidos,correo,tipo_usuario,estado) VALUES
('a1000000-0000-4000-8000-000000000004','auth0|student-streak-test',
 'Estudiante','Sin actividad','student-streak@example.invalid','ESTUDIANTE','PENDIENTE_REGISTRO');
INSERT INTO perfil_usuario(id_usuario,institucion_educativa,matricula) VALUES
('a1000000-0000-4000-8000-000000000004','Institucion sintetica','MAT-0002');
INSERT INTO aceptacion_aviso_privacidad(id_usuario,id_aviso) VALUES
('a1000000-0000-4000-8000-000000000004','a9000000-0000-4000-8000-000000000001');
INSERT INTO aceptacion_terminos_condiciones(id_usuario,id_terminos_version) VALUES
('a1000000-0000-4000-8000-000000000004','aa000000-0000-4000-8000-000000000001');
UPDATE usuario SET estado='ACTIVO',fecha_activacion=clock_timestamp()
WHERE id_usuario='a1000000-0000-4000-8000-000000000004';

INSERT INTO modulo(id_modulo,titulo,descripcion,nivel,orden,creado_por,audiencia) VALUES
('a2000000-0000-4000-8000-000000000001','Mundo sintetico','Descripcion de prueba','BASICO',1,
 'a1000000-0000-4000-8000-000000000001','ESTUDIANTES');
INSERT INTO leccion(id_leccion,id_modulo,orden,creado_por) VALUES
('a3000000-0000-4000-8000-000000000001','a2000000-0000-4000-8000-000000000001',1,
 'a1000000-0000-4000-8000-000000000001');
INSERT INTO leccion_version(
  id_leccion_version,id_leccion,numero_version,titulo,introduccion,idea_clave,
  subtitulo,explicacion,creado_por
) VALUES (
  'a4000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000001',
  1,'Seccion sintetica','Introduccion','Idea clave','Subtitulo','Explicacion',
  'a1000000-0000-4000-8000-000000000001'
);
INSERT INTO dilema(id_dilema,id_modulo,creado_por) VALUES
('a5000000-0000-4000-8000-000000000001','a2000000-0000-4000-8000-000000000001',
 'a1000000-0000-4000-8000-000000000001');
INSERT INTO dilema_version(
  id_dilema_version,id_dilema,id_leccion_version,numero_version,titulo,
  descripcion,pregunta,frase_personaje,consejo_warry,creado_por
) VALUES (
  'a6000000-0000-4000-8000-000000000001','a5000000-0000-4000-8000-000000000001',
  'a4000000-0000-4000-8000-000000000001',1,'Caso sintetico','Situacion de prueba',
  'Pregunta de prueba','Frase sintetica','Consejo sintetico',
  'a1000000-0000-4000-8000-000000000001'
);
INSERT INTO nodo_dilema(id_nodo,id_dilema_version,contenido,tipo_nodo,es_inicial,es_final) VALUES
('a7000000-0000-4000-8000-000000000001','a6000000-0000-4000-8000-000000000001','Inicio','NARRATIVO',true,false),
('a7000000-0000-4000-8000-000000000002','a6000000-0000-4000-8000-000000000001','Eleccion','DECISION',false,false);
INSERT INTO nodo_dilema(id_nodo,id_dilema_version,titulo,contenido,tipo_nodo,es_inicial,es_final) VALUES
('a7000000-0000-4000-8000-000000000003','a6000000-0000-4000-8000-000000000001',
 'Consecuencia sintetica','Descripcion de la consecuencia','RESULTADO',false,true);
INSERT INTO opcion_decision(
  id_opcion,id_dilema_version,id_nodo_origen,id_nodo_destino,texto,orden
) VALUES (
  'a8000000-0000-4000-8000-000000000001','a6000000-0000-4000-8000-000000000001',
  'a7000000-0000-4000-8000-000000000002','a7000000-0000-4000-8000-000000000003',
  'Opcion sintetica',1
);

UPDATE leccion_version SET estado='PUBLICADA',fecha_publicacion=clock_timestamp()
WHERE id_leccion_version='a4000000-0000-4000-8000-000000000001';
UPDATE dilema_version SET estado='PUBLICADA',fecha_publicacion=clock_timestamp()
WHERE id_dilema_version='a6000000-0000-4000-8000-000000000001';
UPDATE modulo SET estado='PUBLICADO'
WHERE id_modulo='a2000000-0000-4000-8000-000000000001';

INSERT INTO avance_mundo(id_usuario,id_modulo,id_ultima_leccion_version) VALUES
('a1000000-0000-4000-8000-000000000002','a2000000-0000-4000-8000-000000000001',
 'a4000000-0000-4000-8000-000000000001');
INSERT INTO insignia(id_insignia,id_modulo,titulo,descripcion) VALUES
('ab000000-0000-4000-8000-000000000001','a2000000-0000-4000-8000-000000000001',
 'Insignia sintetica','Insignia de prueba');
INSERT INTO evento_aprendizaje(
  id_evento_aprendizaje,id_usuario,tipo_evento,id_modulo,id_leccion_version,
  clave_idempotencia,xp_otorgado
) VALUES (
  'ac000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000002',
  'ACTIVIDAD_COMPLETADA','a2000000-0000-4000-8000-000000000001',
  'a4000000-0000-4000-8000-000000000001','activity:section-1',25
);
INSERT INTO evento_aprendizaje(
  id_evento_aprendizaje,id_usuario,tipo_evento,id_modulo,
  clave_idempotencia,xp_otorgado
) VALUES (
  'ac000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000002',
  'MODULO_COMPLETADO','a2000000-0000-4000-8000-000000000001','module:module-1',5
);
INSERT INTO evento_aprendizaje(
  id_evento_aprendizaje,id_usuario,tipo_evento,id_modulo,
  clave_idempotencia,xp_otorgado
) VALUES (
  'ac000000-0000-4000-8000-000000000004','a1000000-0000-4000-8000-000000000004',
  'MODULO_COMPLETADO','a2000000-0000-4000-8000-000000000001','module:module-streak',5
);
SELECT set_config('app.user_id','a1000000-0000-4000-8000-000000000002',true);
SET LOCAL ROLE lawware_app;
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM v_progreso_usuario
    WHERE xp_total=30 AND modulos_completados=1
      AND insignias_obtenidas=1 AND racha_dias>=1 AND porcentaje_avance=100
  ) THEN RAISE EXCEPTION 'Resumen comun de progreso incorrecto'; END IF;
  IF (SELECT count(*) FROM v_modulos_publicados) <> 1
     OR (SELECT count(*) FROM v_lecciones_publicadas) <> 1
     OR (SELECT count(*) FROM v_dilemas_publicados) <> 1
     OR (SELECT count(*) FROM v_dilemas_publicados
         WHERE frase_personaje='Frase sintetica' AND consejo_warry='Consejo sintetico') <> 1
     OR (SELECT count(*) FROM v_nodos_publicados WHERE titulo='Consecuencia sintetica') <> 1 THEN
    RAISE EXCEPTION 'Contenido publicado o audiencia no visible para estudiante';
  END IF;
  IF (SELECT count(*) FROM v_insignias_usuario WHERE obtenida_en IS NULL) <> 0
     OR (SELECT count(*) FROM v_insignias_usuario
         WHERE id_insignia='ab000000-0000-4000-8000-000000000001') <> 1
     OR (SELECT count(*) FROM avance_mundo) <> 1 THEN
    RAISE EXCEPTION 'Insignia o reanudacion no se conserva';
  END IF;
END
$$;

SELECT set_config('app.user_id','a1000000-0000-4000-8000-000000000004',true);
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM v_progreso_usuario
    WHERE xp_total=5 AND modulos_completados=1
      AND insignias_obtenidas=1 AND racha_dias=0
  ) THEN
    RAISE EXCEPTION 'Completar un modulo sin actividad no debe extender la racha';
  END IF;
END
$$;

SELECT set_config('app.user_id','a1000000-0000-4000-8000-000000000003',true);
DO $$
BEGIN
  IF (SELECT count(*) FROM v_modulos_publicados) <> 0
     OR (SELECT count(*) FROM evento_aprendizaje) <> 0
     OR (SELECT count(*) FROM avance_mundo) <> 0 THEN
    RAISE EXCEPTION 'La audiencia o RLS permitio acceso cruzado';
  END IF;
END
$$;
RESET ROLE;

DO $$
BEGIN
  BEGIN
    UPDATE evento_aprendizaje SET xp_otorgado=999
    WHERE id_evento_aprendizaje='ac000000-0000-4000-8000-000000000001';
    RAISE EXCEPTION 'FALLO: ledger mutable';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN
    IF SQLERRM NOT LIKE 'El ledger de aprendizaje es inmutable%' THEN RAISE; END IF;
  END;
END
$$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
