-- LawWare v2.0 - Roles tecnicos, consultas seguras y RLS
-- Ejecutar como propietario de lawware, NO usar runtime como owner.
-- Roles NOLOGIN: asignar a LOGINs distintos fuera de este archivo.
BEGIN;
DO $$
DECLARE n text;
BEGIN
 FOREACH n IN ARRAY ARRAY[
   'lawware_app','lawware_auth_service','lawware_editor_service',
   'lawware_grading_service','lawware_progress_service',
   'lawware_privacy_service','lawware_admin_service','lawware_audit_writer'
 ] LOOP
   IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname=n) THEN
     EXECUTE format('CREATE ROLE %I NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS',n);
   END IF;
 END LOOP;
END $$;

REVOKE ALL ON SCHEMA lawware FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA lawware FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA lawware FROM PUBLIC;
GRANT USAGE ON SCHEMA lawware TO
 lawware_app, lawware_auth_service, lawware_editor_service,
 lawware_grading_service, lawware_progress_service,
 lawware_privacy_service, lawware_admin_service, lawware_audit_writer;

-- Configuracion contextual por transaccion, desde Node.js DESPUES de verificar JWT Auth0:
-- BEGIN; SELECT set_config('app.user_id', $1::text, true); ...; COMMIT;
-- IMPORTANTE: app.user_id es un GUC modificable por SQL; no es identidad fuerte
-- ante inyeccion SQL. No exponer consultas SQL arbitrarias al usuario.
CREATE FUNCTION lawware.fn_app_user_id()
RETURNS uuid LANGUAGE sql STABLE AS $$
 SELECT NULLIF(current_setting('app.user_id',true),'')::uuid
$$;
REVOKE ALL ON FUNCTION lawware.fn_app_user_id() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION lawware.fn_app_user_id() TO
 lawware_app, lawware_auth_service, lawware_editor_service,
 lawware_grading_service, lawware_progress_service,
 lawware_privacy_service, lawware_admin_service, lawware_audit_writer;

-- VISTAS DEL ALUMNO: ningun acceso a es_correcta o respuesta_esperada.
-- Vista propiedad de migrador de confianza; filtro de estado en la vista.
-- No otorgar SELECT en pregunta/opcion_pregunta a lawware_app.
CREATE VIEW lawware.v_modulos_publicados WITH (security_barrier=true) AS
 SELECT id_modulo,titulo,descripcion,nivel,orden FROM lawware.modulo WHERE estado='PUBLICADO';
CREATE VIEW lawware.v_lecciones_publicadas WITH (security_barrier=true) AS
 SELECT v.id_leccion_version,v.id_leccion,v.numero_version,v.titulo,v.contenido
 FROM lawware.leccion_version v JOIN lawware.leccion l USING(id_leccion)
 JOIN lawware.modulo m ON m.id_modulo=l.id_modulo
 WHERE v.estado='PUBLICADA' AND l.estado_general='ACTIVO' AND m.estado='PUBLICADO';
CREATE VIEW lawware.v_evaluaciones_publicadas WITH (security_barrier=true) AS
 SELECT v.id_evaluacion_version,v.id_evaluacion,v.numero_version,v.titulo,v.descripcion
 FROM lawware.evaluacion_version v JOIN lawware.evaluacion e USING(id_evaluacion)
 JOIN lawware.modulo m ON m.id_modulo=e.id_modulo
 WHERE v.estado='PUBLICADA' AND e.estado_general='ACTIVO' AND m.estado='PUBLICADO';
CREATE VIEW lawware.v_preguntas_publicadas WITH (security_barrier=true) AS
 SELECT p.id_pregunta,p.id_evaluacion_version,p.texto,p.tipo_pregunta,p.puntaje,p.orden
 FROM lawware.pregunta p JOIN lawware.evaluacion_version v USING(id_evaluacion_version)
 JOIN lawware.evaluacion e USING(id_evaluacion) JOIN lawware.modulo m ON m.id_modulo=e.id_modulo
 WHERE v.estado='PUBLICADA' AND e.estado_general='ACTIVO' AND m.estado='PUBLICADO';
CREATE VIEW lawware.v_opciones_publicadas WITH (security_barrier=true) AS
 SELECT op.id_opcion_pregunta,op.id_pregunta,op.texto,op.orden
 FROM lawware.opcion_pregunta op JOIN lawware.pregunta p USING(id_pregunta)
 JOIN lawware.evaluacion_version v USING(id_evaluacion_version)
 JOIN lawware.evaluacion e USING(id_evaluacion) JOIN lawware.modulo m ON m.id_modulo=e.id_modulo
 WHERE v.estado='PUBLICADA' AND e.estado_general='ACTIVO' AND m.estado='PUBLICADO';
CREATE VIEW lawware.v_dilemas_publicados WITH (security_barrier=true) AS
 SELECT dv.id_dilema_version,dv.id_dilema,dv.numero_version,dv.titulo,dv.descripcion
 FROM lawware.dilema_version dv JOIN lawware.dilema d USING(id_dilema)
 JOIN lawware.modulo m ON m.id_modulo=d.id_modulo
 WHERE dv.estado='PUBLICADA' AND d.estado_general='ACTIVO' AND m.estado='PUBLICADO';
CREATE VIEW lawware.v_nodos_publicados WITH (security_barrier=true) AS
 SELECT nd.id_nodo,nd.id_dilema_version,nd.contenido,nd.tipo_nodo,nd.es_inicial,nd.es_final
 FROM lawware.nodo_dilema nd JOIN lawware.dilema_version dv USING(id_dilema_version)
 JOIN lawware.dilema d USING(id_dilema) JOIN lawware.modulo m ON m.id_modulo=d.id_modulo
 WHERE dv.estado='PUBLICADA' AND d.estado_general='ACTIVO' AND m.estado='PUBLICADO';
CREATE VIEW lawware.v_decisiones_publicadas WITH (security_barrier=true) AS
 SELECT od.id_opcion,od.id_dilema_version,od.id_nodo_origen,od.id_nodo_destino,od.texto,od.orden
 FROM lawware.opcion_decision od JOIN lawware.dilema_version dv USING(id_dilema_version)
 JOIN lawware.dilema d USING(id_dilema) JOIN lawware.modulo m ON m.id_modulo=d.id_modulo
 WHERE dv.estado='PUBLICADA' AND d.estado_general='ACTIVO' AND m.estado='PUBLICADO';
GRANT SELECT ON
 lawware.v_modulos_publicados,lawware.v_lecciones_publicadas,
 lawware.v_evaluaciones_publicadas,lawware.v_preguntas_publicadas,
 lawware.v_opciones_publicadas,lawware.v_dilemas_publicados,
 lawware.v_nodos_publicados,lawware.v_decisiones_publicadas
TO lawware_app;

-- AUTH: solo servicio que valida Auth0 y resuelve sub->uuid; sin acceso para usuario web.
GRANT SELECT,INSERT,UPDATE ON lawware.usuario TO lawware_auth_service;
-- EDITOR: operaciones editoriales deben tener autorizacion por recurso en Node.js.
GRANT SELECT,INSERT,UPDATE,DELETE ON
 lawware.modulo,lawware.leccion,lawware.leccion_version,
 lawware.dilema,lawware.dilema_version,lawware.personaje,
 lawware.dilema_version_personaje,lawware.nodo_dilema,lawware.opcion_decision,
 lawware.evaluacion,lawware.evaluacion_version,lawware.pregunta,lawware.opcion_pregunta
TO lawware_editor_service;
GRANT SELECT(id_usuario) ON lawware.usuario TO lawware_editor_service;
-- GRADING: solo escribe respuestas, el trigger calcula calificacion.
GRANT SELECT ON lawware.pregunta,lawware.opcion_pregunta,lawware.evaluacion_version TO lawware_grading_service;
GRANT SELECT,INSERT ON lawware.respuesta_intento TO lawware_grading_service;
GRANT SELECT,INSERT ON lawware.intento_evaluacion TO lawware_grading_service;
GRANT UPDATE(estado,fecha_fin) ON lawware.intento_evaluacion TO lawware_grading_service;
-- Progreso: solo estado/navegacion, no calificaciones ni autorizaciones.
GRANT SELECT,INSERT,UPDATE ON lawware.avance_leccion TO lawware_progress_service;
GRANT SELECT,INSERT ON lawware.sesion_dilema TO lawware_progress_service;
GRANT SELECT,INSERT ON lawware.decision_usuario_dilema TO lawware_progress_service;
-- Privacidad: servicio independiente. Registro de evidencia no es UPDATE ordinario.
GRANT SELECT,INSERT ON lawware.aviso_presentacion,lawware.consentimiento,
 lawware.consentimiento_finalidad TO lawware_privacy_service;
GRANT UPDATE(id_usuario) ON lawware.consentimiento TO lawware_privacy_service;
GRANT SELECT,INSERT,UPDATE ON lawware.solicitud_privacidad TO lawware_privacy_service;
GRANT SELECT ON lawware.aviso_privacidad,lawware.aviso_finalidad,lawware.finalidad_tratamiento
 TO lawware_privacy_service;
-- ADMIN: PRIVILEGIOS DE MODIFICAR RBAC NO SE OTORGAN A lawware_app.
GRANT SELECT,INSERT,UPDATE,DELETE ON lawware.rol,lawware.permiso,
 lawware.usuario_rol,lawware.rol_permiso TO lawware_admin_service;
GRANT SELECT ON lawware.usuario TO lawware_admin_service;
GRANT SELECT,INSERT,UPDATE,DELETE ON lawware.aviso_privacidad,
 lawware.aviso_finalidad,lawware.finalidad_tratamiento TO lawware_admin_service;
-- Unico rol de registro de auditoria; NO UPDATE/DELETE.
GRANT INSERT ON lawware.auditoria TO lawware_audit_writer;

-- El rol ordinario de API consulta solo sus propios registros, no escribe notas.
GRANT SELECT(id_usuario,nombre,correo,estado,fecha_registro,fecha_activacion)
 ON lawware.usuario TO lawware_app;
GRANT SELECT ON lawware.avance_leccion,lawware.intento_evaluacion,
 lawware.respuesta_intento,lawware.sesion_dilema,
 lawware.decision_usuario_dilema,lawware.consentimiento,
 lawware.consentimiento_finalidad,lawware.solicitud_privacidad
 TO lawware_app;
GRANT INSERT(id_usuario,tipo,descripcion) ON lawware.solicitud_privacidad TO lawware_app;

-- RLS: el rol normal solo ve sus filas; servicios tecnicos usan politicas separadas.
ALTER TABLE lawware.usuario ENABLE ROW LEVEL SECURITY;
ALTER TABLE lawware.avance_leccion ENABLE ROW LEVEL SECURITY;
ALTER TABLE lawware.intento_evaluacion ENABLE ROW LEVEL SECURITY;
ALTER TABLE lawware.respuesta_intento ENABLE ROW LEVEL SECURITY;
ALTER TABLE lawware.sesion_dilema ENABLE ROW LEVEL SECURITY;
ALTER TABLE lawware.decision_usuario_dilema ENABLE ROW LEVEL SECURITY;
ALTER TABLE lawware.aviso_presentacion ENABLE ROW LEVEL SECURITY;
ALTER TABLE lawware.consentimiento ENABLE ROW LEVEL SECURITY;
ALTER TABLE lawware.consentimiento_finalidad ENABLE ROW LEVEL SECURITY;
ALTER TABLE lawware.solicitud_privacidad ENABLE ROW LEVEL SECURITY;

CREATE POLICY p_usuario_owner ON lawware.usuario
 FOR SELECT TO lawware_app USING(id_usuario=lawware.fn_app_user_id());
CREATE POLICY p_usuario_auth ON lawware.usuario
 FOR ALL TO lawware_auth_service USING(true) WITH CHECK(true);
CREATE POLICY p_usuario_admin ON lawware.usuario
 FOR SELECT TO lawware_admin_service USING(true);
CREATE POLICY p_usuario_editor ON lawware.usuario
 FOR SELECT TO lawware_editor_service USING(true);

CREATE POLICY p_avance_propietario ON lawware.avance_leccion
 FOR SELECT TO lawware_app USING(id_usuario=lawware.fn_app_user_id());
CREATE POLICY p_avance_escritura ON lawware.avance_leccion
 FOR ALL TO lawware_progress_service
 USING(id_usuario=lawware.fn_app_user_id()) WITH CHECK(id_usuario=lawware.fn_app_user_id());

CREATE POLICY p_intento_propietario ON lawware.intento_evaluacion
 FOR SELECT TO lawware_app USING(id_usuario=lawware.fn_app_user_id());
CREATE POLICY p_intento_grader ON lawware.intento_evaluacion
 FOR ALL TO lawware_grading_service
 USING(id_usuario=lawware.fn_app_user_id()) WITH CHECK(id_usuario=lawware.fn_app_user_id());

CREATE POLICY p_respuesta_owner ON lawware.respuesta_intento
 FOR SELECT TO lawware_app USING(EXISTS(
 SELECT 1 FROM lawware.intento_evaluacion i WHERE i.id_intento=respuesta_intento.id_intento
 AND i.id_usuario=lawware.fn_app_user_id()));
CREATE POLICY p_respuesta_grader ON lawware.respuesta_intento
 FOR ALL TO lawware_grading_service USING(EXISTS(
 SELECT 1 FROM lawware.intento_evaluacion i WHERE i.id_intento=respuesta_intento.id_intento
 AND i.id_usuario=lawware.fn_app_user_id())) WITH CHECK(EXISTS(
 SELECT 1 FROM lawware.intento_evaluacion i WHERE i.id_intento=respuesta_intento.id_intento
 AND i.id_usuario=lawware.fn_app_user_id()));

CREATE POLICY p_sesion_owner ON lawware.sesion_dilema
 FOR SELECT TO lawware_app USING(id_usuario=lawware.fn_app_user_id());
CREATE POLICY p_sesion_progress ON lawware.sesion_dilema
 FOR ALL TO lawware_progress_service
 USING(id_usuario=lawware.fn_app_user_id()) WITH CHECK(id_usuario=lawware.fn_app_user_id());

CREATE POLICY p_decision_owner ON lawware.decision_usuario_dilema
 FOR SELECT TO lawware_app USING(EXISTS(
 SELECT 1 FROM lawware.sesion_dilema s WHERE s.id_sesion_dilema=decision_usuario_dilema.id_sesion_dilema
 AND s.id_usuario=lawware.fn_app_user_id()));
CREATE POLICY p_decision_progress ON lawware.decision_usuario_dilema
 FOR ALL TO lawware_progress_service USING(EXISTS(
 SELECT 1 FROM lawware.sesion_dilema s WHERE s.id_sesion_dilema=decision_usuario_dilema.id_sesion_dilema
 AND s.id_usuario=lawware.fn_app_user_id())) WITH CHECK(EXISTS(
 SELECT 1 FROM lawware.sesion_dilema s WHERE s.id_sesion_dilema=decision_usuario_dilema.id_sesion_dilema
 AND s.id_usuario=lawware.fn_app_user_id()));

CREATE POLICY p_presentacion_service ON lawware.aviso_presentacion
 FOR ALL TO lawware_privacy_service USING(true) WITH CHECK(true);
CREATE POLICY p_consent_owner ON lawware.consentimiento
 FOR SELECT TO lawware_app USING(id_usuario=lawware.fn_app_user_id());
CREATE POLICY p_consent_service ON lawware.consentimiento
 FOR ALL TO lawware_privacy_service USING(true) WITH CHECK(true);
CREATE POLICY p_cf_owner ON lawware.consentimiento_finalidad
 FOR SELECT TO lawware_app USING(EXISTS(
 SELECT 1 FROM lawware.consentimiento c WHERE c.id_consentimiento=consentimiento_finalidad.id_consentimiento
 AND c.id_usuario=lawware.fn_app_user_id()));
CREATE POLICY p_cf_service ON lawware.consentimiento_finalidad
 FOR ALL TO lawware_privacy_service USING(true) WITH CHECK(true);
CREATE POLICY p_solicitud_owner ON lawware.solicitud_privacidad
 FOR SELECT TO lawware_app USING(id_usuario=lawware.fn_app_user_id());
CREATE POLICY p_solicitud_insert_owner ON lawware.solicitud_privacidad
 FOR INSERT TO lawware_app WITH CHECK(id_usuario=lawware.fn_app_user_id());
CREATE POLICY p_solicitud_service ON lawware.solicitud_privacidad
 FOR ALL TO lawware_privacy_service USING(true) WITH CHECK(true);

-- Limitar funciones elevadas: por defecto EXECUTE suele ser PUBLIC.
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA lawware FROM PUBLIC;
-- Triggers ya funcionan aunque la app no tenga EXECUTE; solo runtime helper permitido.
GRANT EXECUTE ON FUNCTION lawware.fn_app_user_id() TO
 lawware_app,lawware_auth_service,lawware_editor_service,lawware_grading_service,
 lawware_progress_service,lawware_privacy_service,lawware_admin_service;
-- Minimizacion de IP: invocable solo por el servicio de privacidad autorizado.
GRANT EXECUTE ON FUNCTION lawware.fn_minimizar_ip_presentacion(uuid) TO lawware_privacy_service;
COMMIT;
