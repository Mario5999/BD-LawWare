-- LawWare v2.0 - Integridad adversarial / inmutabilidad
-- Ejecutar despues de v2_00_esquema.sql, como owner de los objetos.
BEGIN;
SET LOCAL search_path = lawware, pg_catalog, pg_temp;

-- Marca temporal de auditoria controlada por PostgreSQL, no por el cliente.
CREATE FUNCTION lawware.fn_timestamp_auditoria()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
BEGIN NEW.fecha_evento:=clock_timestamp(); RETURN NEW; END $$;
CREATE TRIGGER tr_timestamp_auditoria BEFORE INSERT ON auditoria
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_timestamp_auditoria();

-- Versiones: una vez publicadas (o retiradas), solo se permite PUBLICADA -> RETIRADA.
-- No se permite INSERT directo en estado publicado, que eludiria la validacion.
CREATE FUNCTION lawware.fn_version_inmutable()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
BEGIN
 IF TG_OP='INSERT' THEN
   IF NEW.estado <> 'BORRADOR' OR NEW.fecha_publicacion IS NOT NULL THEN
     RAISE EXCEPTION 'Las versiones se crean como borradores; publicar mediante UPDATE validado';
   END IF;
   RETURN NEW;
 ELSIF TG_OP='DELETE' THEN
   IF OLD.fecha_publicacion IS NOT NULL THEN
     RAISE EXCEPTION 'No se puede eliminar una version publicada/retirada';
   END IF;
   RETURN OLD;
 END IF;
 IF OLD.fecha_publicacion IS NOT NULL THEN
    IF NOT (OLD.estado='PUBLICADA' AND NEW.estado='RETIRADA'
         AND (to_jsonb(NEW)-'estado')=(to_jsonb(OLD)-'estado')) THEN
      RAISE EXCEPTION 'Version historica inmutable';
    END IF;
 ELSIF NEW.estado='RETIRADA' THEN
    RAISE EXCEPTION 'Un borrador no puede retirarse sin publicarse';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER tr_leccion_version_inmutable BEFORE INSERT OR UPDATE OR DELETE
 ON leccion_version FOR EACH ROW EXECUTE FUNCTION lawware.fn_version_inmutable();
CREATE TRIGGER tr_dilema_version_inmutable BEFORE INSERT OR UPDATE OR DELETE
 ON dilema_version FOR EACH ROW EXECUTE FUNCTION lawware.fn_version_inmutable();
CREATE TRIGGER tr_evaluacion_version_inmutable BEFORE INSERT OR UPDATE OR DELETE
 ON evaluacion_version FOR EACH ROW EXECUTE FUNCTION lawware.fn_version_inmutable();

-- Publicaciones: transicion controlada, no por INSERT ya publicado.
CREATE FUNCTION lawware.fn_validar_publicacion()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE n integer; n_mal integer;
BEGIN
 IF NEW.estado <> 'PUBLICADA' OR OLD.estado = 'PUBLICADA' THEN RETURN NEW; END IF;
 IF OLD.estado <> 'BORRADOR' OR NEW.fecha_publicacion IS NULL THEN
   RAISE EXCEPTION 'Transicion de publicacion invalida';
 END IF;
 IF TG_TABLE_NAME='leccion_version' THEN
   IF NULLIF(btrim(NEW.titulo),'') IS NULL OR NULLIF(btrim(NEW.contenido),'') IS NULL THEN
     RAISE EXCEPTION 'La leccion necesita titulo y contenido';
   END IF;
 ELSIF TG_TABLE_NAME='dilema_version' THEN
   SELECT count(*) INTO n FROM lawware.nodo_dilema WHERE id_dilema_version=NEW.id_dilema_version AND es_inicial;
   IF n<>1 THEN RAISE EXCEPTION 'Dilema sin exactamente un nodo inicial'; END IF;
   SELECT count(*) INTO n FROM lawware.nodo_dilema WHERE id_dilema_version=NEW.id_dilema_version AND es_final;
   IF n<1 THEN RAISE EXCEPTION 'Dilema sin nodo final'; END IF;
   SELECT count(*) INTO n_mal FROM lawware.nodo_dilema nd
   WHERE nd.id_dilema_version=NEW.id_dilema_version AND nd.tipo_nodo='DECISION'
    AND NOT EXISTS (SELECT 1 FROM lawware.opcion_decision od WHERE od.id_nodo_origen=nd.id_nodo);
   IF n_mal>0 THEN RAISE EXCEPTION 'Dilema con nodo de decision sin opciones'; END IF;
 ELSIF TG_TABLE_NAME='evaluacion_version' THEN
   SELECT count(*) INTO n FROM lawware.pregunta WHERE id_evaluacion_version=NEW.id_evaluacion_version;
   IF n<1 THEN RAISE EXCEPTION 'Evaluacion sin preguntas'; END IF;
   SELECT count(*) INTO n_mal FROM lawware.pregunta p
   WHERE p.id_evaluacion_version=NEW.id_evaluacion_version
     AND p.tipo_pregunta='OPCION_MULTIPLE'
     AND ( (SELECT count(*) FROM lawware.opcion_pregunta op WHERE op.id_pregunta=p.id_pregunta)<2
        OR (SELECT count(*) FROM lawware.opcion_pregunta op WHERE op.id_pregunta=p.id_pregunta AND op.es_correcta)<>1 );
   IF n_mal>0 THEN RAISE EXCEPTION 'Opcion multiple necesita al menos dos opciones y exactamente una correcta'; END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER tr_publicar_leccion BEFORE UPDATE OF estado ON leccion_version
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_validar_publicacion();
CREATE TRIGGER tr_publicar_dilema BEFORE UPDATE OF estado ON dilema_version
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_validar_publicacion();
CREATE TRIGGER tr_publicar_evaluacion BEFORE UPDATE OF estado ON evaluacion_version
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_validar_publicacion();

-- Hojas de version: impedir INSERT/UPDATE/DELETE cuando version padre no sea BORRADOR.
-- Bloqueo FOR SHARE serializa los cambios del hijo con la publicacion del padre.
CREATE FUNCTION lawware.fn_hijo_solo_borrador()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE v_old uuid; v_new uuid; s text;
BEGIN
 IF TG_TABLE_NAME='dilema_version_personaje' OR TG_TABLE_NAME='nodo_dilema' OR TG_TABLE_NAME='opcion_decision' THEN
   IF TG_OP<>'INSERT' THEN v_old:=OLD.id_dilema_version; END IF;
   IF TG_OP<>'DELETE' THEN v_new:=NEW.id_dilema_version; END IF;
   IF v_old IS NOT NULL THEN
     SELECT estado INTO s FROM lawware.dilema_version WHERE id_dilema_version=v_old FOR SHARE;
     IF s IS DISTINCT FROM 'BORRADOR' THEN RAISE EXCEPTION 'Dilema historico: contenido inmutable'; END IF;
   END IF;
   IF v_new IS NOT NULL AND v_new IS DISTINCT FROM v_old THEN
     SELECT estado INTO s FROM lawware.dilema_version WHERE id_dilema_version=v_new FOR SHARE;
     IF s IS DISTINCT FROM 'BORRADOR' THEN RAISE EXCEPTION 'Dilema historico: contenido inmutable'; END IF;
   END IF;
 ELSE
   IF TG_TABLE_NAME='pregunta' THEN
     IF TG_OP<>'INSERT' THEN v_old:=OLD.id_evaluacion_version; END IF;
     IF TG_OP<>'DELETE' THEN v_new:=NEW.id_evaluacion_version; END IF;
   ELSE -- opcion_pregunta: version por pregunta
     IF TG_OP<>'INSERT' THEN
       SELECT id_evaluacion_version INTO v_old FROM lawware.pregunta WHERE id_pregunta=OLD.id_pregunta;
     END IF;
     IF TG_OP<>'DELETE' THEN
       SELECT id_evaluacion_version INTO v_new FROM lawware.pregunta WHERE id_pregunta=NEW.id_pregunta;
     END IF;
   END IF;
   IF v_old IS NOT NULL THEN
     SELECT estado INTO s FROM lawware.evaluacion_version WHERE id_evaluacion_version=v_old FOR SHARE;
     IF s IS DISTINCT FROM 'BORRADOR' THEN RAISE EXCEPTION 'Evaluacion historica: preguntas inmutables'; END IF;
   END IF;
   IF v_new IS NOT NULL AND v_new IS DISTINCT FROM v_old THEN
     SELECT estado INTO s FROM lawware.evaluacion_version WHERE id_evaluacion_version=v_new FOR SHARE;
     IF s IS DISTINCT FROM 'BORRADOR' THEN RAISE EXCEPTION 'Evaluacion historica: preguntas inmutables'; END IF;
   END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END $$;
CREATE TRIGGER tr_dvp_borrador BEFORE INSERT OR UPDATE OR DELETE ON dilema_version_personaje
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_hijo_solo_borrador();
CREATE TRIGGER tr_nodo_borrador BEFORE INSERT OR UPDATE OR DELETE ON nodo_dilema
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_hijo_solo_borrador();
CREATE TRIGGER tr_opcion_decision_borrador BEFORE INSERT OR UPDATE OR DELETE ON opcion_decision
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_hijo_solo_borrador();
CREATE TRIGGER tr_pregunta_borrador BEFORE INSERT OR UPDATE OR DELETE ON pregunta
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_hijo_solo_borrador();
CREATE TRIGGER tr_opcion_pregunta_borrador BEFORE INSERT OR UPDATE OR DELETE ON opcion_pregunta
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_hijo_solo_borrador();

-- Historial de respuestas: el sistema (nunca el frontend) calcula correccion y puntos.
CREATE FUNCTION lawware.fn_calificar_respuesta()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE v_tipo text; v_puntaje numeric; v_correcta text; v_es_correcta boolean; v_estado text;
BEGIN
 SELECT estado INTO v_estado FROM lawware.intento_evaluacion
 WHERE id_intento=NEW.id_intento FOR UPDATE;
 IF v_estado IS DISTINCT FROM 'EN_PROGRESO' THEN
   RAISE EXCEPTION 'No se puede responder un intento cerrado';
 END IF;
 SELECT tipo_pregunta,puntaje,respuesta_esperada INTO v_tipo,v_puntaje,v_correcta
 FROM lawware.pregunta WHERE id_pregunta=NEW.id_pregunta;
 IF v_tipo='OPCION_MULTIPLE' THEN
   IF NEW.id_opcion_pregunta IS NULL OR NEW.respuesta_texto IS NOT NULL THEN
     RAISE EXCEPTION 'Formato de respuesta incorrecto';
   END IF;
   SELECT es_correcta INTO v_es_correcta FROM lawware.opcion_pregunta
   WHERE id_opcion_pregunta=NEW.id_opcion_pregunta AND id_pregunta=NEW.id_pregunta;
   IF NOT FOUND THEN RAISE EXCEPTION 'Opcion no pertenece a pregunta'; END IF;
 ELSIF v_tipo='COMPLETAR' THEN
   IF NEW.id_opcion_pregunta IS NOT NULL OR NEW.respuesta_texto IS NULL THEN
     RAISE EXCEPTION 'Formato de respuesta incorrecto';
   END IF;
   -- Regla provisional MVP: coincidencia exacta, sin distinguir mayusculas/espacios extremos.
   v_es_correcta := lower(btrim(NEW.respuesta_texto)) = lower(btrim(v_correcta));
 ELSE
   RAISE EXCEPTION 'Tipo de pregunta desconocido';
 END IF;
 NEW.es_correcta := v_es_correcta;
 NEW.puntaje_obtenido := CASE WHEN v_es_correcta THEN v_puntaje ELSE 0 END;
 NEW.fecha_respuesta := clock_timestamp();
 RETURN NEW;
END $$;
CREATE TRIGGER tr_calificar_respuesta BEFORE INSERT ON respuesta_intento
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_calificar_respuesta();

CREATE FUNCTION lawware.fn_sumar_intento()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,lawware,pg_temp AS $$
BEGIN
 UPDATE lawware.intento_evaluacion SET puntuacion_obtenida=(
   SELECT COALESCE(sum(puntaje_obtenido),0) FROM lawware.respuesta_intento
   WHERE id_intento=NEW.id_intento)
 WHERE id_intento=NEW.id_intento;
 RETURN NULL;
END $$;
CREATE TRIGGER tr_sumar_intento AFTER INSERT ON respuesta_intento
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_sumar_intento();

-- Respuestas, auditoria, presentaciones y eventos de consentimiento: append-only.
CREATE FUNCTION lawware.fn_no_cambiar_evidencia()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
BEGIN RAISE EXCEPTION 'Evidencia historica: prohibido actualizar o borrar %',TG_TABLE_NAME; END $$;
CREATE TRIGGER tr_respuesta_append_only BEFORE UPDATE OR DELETE ON respuesta_intento
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_no_cambiar_evidencia();
CREATE TRIGGER tr_auditoria_append_only BEFORE UPDATE OR DELETE ON auditoria
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_no_cambiar_evidencia();
-- La IP puede minimizarse por politica de retencion mediante funcion controlada.
CREATE FUNCTION lawware.fn_presentacion_casi_inmutable()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
BEGIN
 IF TG_OP='UPDATE' AND OLD.direccion_ip IS NOT NULL AND NEW.direccion_ip IS NULL
    AND NEW.fecha_redaccion_ip IS NOT NULL
    AND (to_jsonb(NEW)-'direccion_ip'-'fecha_redaccion_ip') =
        (to_jsonb(OLD)-'direccion_ip'-'fecha_redaccion_ip') THEN
   RETURN NEW;
 END IF;
 RAISE EXCEPTION 'Presentacion historica inmutable salvo minimizacion de IP';
END $$;
CREATE TRIGGER tr_presentacion_casi_inmutable BEFORE UPDATE OR DELETE ON aviso_presentacion
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_presentacion_casi_inmutable();

CREATE FUNCTION lawware.fn_minimizar_ip_presentacion(p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE n int;
BEGIN
 UPDATE lawware.aviso_presentacion
 SET direccion_ip=NULL, fecha_redaccion_ip=clock_timestamp()
 WHERE id_presentacion=p_id AND direccion_ip IS NOT NULL;
 GET DIAGNOSTICS n=ROW_COUNT;
 IF n>0 THEN
  INSERT INTO lawware.auditoria(accion,tipo_entidad,id_objeto,resultado,datos_contexto)
  VALUES('MINIMIZACION_IP','aviso_presentacion',p_id,'EXITO',
      jsonb_build_object('razon','politica_retencion'));
 END IF;
 RETURN n>0;
END $$;
CREATE TRIGGER tr_cf_append_only BEFORE UPDATE OR DELETE ON consentimiento_finalidad
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_no_cambiar_evidencia();

-- Eventos de consentimiento son append-only salvo vinculacion NULL -> UUID una sola vez.
CREATE FUNCTION lawware.fn_consentimiento_solo_vinculacion()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Evento de consentimiento inmutable'; END IF;
 IF OLD.id_usuario IS NULL AND NEW.id_usuario IS NOT NULL
    AND (to_jsonb(NEW)-'id_usuario')=(to_jsonb(OLD)-'id_usuario') THEN
    RETURN NEW;
 END IF;
 RAISE EXCEPTION 'Evento de consentimiento inmutable salvo vincular por unica vez';
END $$;
CREATE TRIGGER tr_consentimiento_historia BEFORE UPDATE OR DELETE ON consentimiento
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_consentimiento_solo_vinculacion();

-- Avisos: al dejar borrador no se puede modificar contenido, hash, version ni tipo.
CREATE FUNCTION lawware.fn_aviso_inmutable()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
BEGIN
 IF TG_OP='DELETE' THEN
   IF OLD.estado <> 'BORRADOR' THEN RAISE EXCEPTION 'Aviso historico inmutable'; END IF;
   RETURN OLD;
 ELSIF TG_OP='UPDATE' THEN
   IF OLD.estado <> 'BORRADOR' AND (
      NEW.id_aviso IS DISTINCT FROM OLD.id_aviso OR
      NEW.version IS DISTINCT FROM OLD.version OR
      NEW.tipo_aviso IS DISTINCT FROM OLD.tipo_aviso OR
      NEW.contenido IS DISTINCT FROM OLD.contenido OR
      NEW.hash_contenido IS DISTINCT FROM OLD.hash_contenido OR
      NEW.creado_por IS DISTINCT FROM OLD.creado_por OR
      NEW.fecha_publicacion IS DISTINCT FROM OLD.fecha_publicacion OR
      NEW.fecha_vigencia IS DISTINCT FROM OLD.fecha_vigencia OR
      NEW.estado NOT IN ('VIGENTE','HISTORICO','RETIRADO')
   ) THEN RAISE EXCEPTION 'Contenido de aviso historico inmutable'; END IF;
   IF OLD.estado IN ('HISTORICO','RETIRADO') AND NEW.estado IS DISTINCT FROM OLD.estado THEN
      RAISE EXCEPTION 'Aviso historico no puede reactivarse';
   END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER tr_aviso_inmutable BEFORE UPDATE OR DELETE ON aviso_privacidad
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_aviso_inmutable();

-- Composicion del aviso bloqueada al salir de BORRADOR.
CREATE FUNCTION lawware.fn_finalidades_aviso_borrador()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE v_old uuid; v_new uuid; s text;
BEGIN
 IF TG_OP<>'INSERT' THEN v_old:=OLD.id_aviso; END IF;
 IF TG_OP<>'DELETE' THEN v_new:=NEW.id_aviso; END IF;
 IF v_old IS NOT NULL THEN
  SELECT estado INTO s FROM lawware.aviso_privacidad WHERE id_aviso=v_old FOR SHARE;
  IF s IS DISTINCT FROM 'BORRADOR' THEN RAISE EXCEPTION 'Finalidades de aviso publicado inmutables'; END IF;
 END IF;
 IF v_new IS NOT NULL AND v_new IS DISTINCT FROM v_old THEN
  SELECT estado INTO s FROM lawware.aviso_privacidad WHERE id_aviso=v_new FOR SHARE;
  IF s IS DISTINCT FROM 'BORRADOR' THEN RAISE EXCEPTION 'Finalidades de aviso publicado inmutables'; END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END $$;
CREATE TRIGGER tr_aviso_finalidades_inmutable BEFORE INSERT OR UPDATE OR DELETE ON aviso_finalidad
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_finalidades_aviso_borrador();

-- Congelar nombre/descripcion de finalidad ya usada en un aviso publicado.
CREATE FUNCTION lawware.fn_finalidad_estable()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
BEGIN
 IF TG_OP='DELETE' AND EXISTS(
   SELECT 1 FROM lawware.aviso_finalidad af JOIN lawware.aviso_privacidad ap USING(id_aviso)
   WHERE af.id_finalidad=OLD.id_finalidad AND ap.estado<>'BORRADOR'
 ) THEN RAISE EXCEPTION 'No borrar finalidad de aviso historico'; END IF;
 IF TG_OP='UPDATE' AND (
      NEW.codigo IS DISTINCT FROM OLD.codigo OR NEW.nombre IS DISTINCT FROM OLD.nombre OR
      NEW.descripcion IS DISTINCT FROM OLD.descripcion
 ) AND EXISTS(
   SELECT 1 FROM lawware.aviso_finalidad af JOIN lawware.aviso_privacidad ap USING(id_aviso)
   WHERE af.id_finalidad=OLD.id_finalidad AND ap.estado<>'BORRADOR'
 ) THEN RAISE EXCEPTION 'Finalidad historica inmutable'; END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END $$;
CREATE TRIGGER tr_finalidad_estable BEFORE UPDATE OR DELETE ON finalidad_tratamiento
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_finalidad_estable();

-- Un aviso presentado debe estar vigente en ese momento.
CREATE FUNCTION lawware.fn_aviso_presentable()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE s text;
BEGIN
 SELECT estado INTO s FROM lawware.aviso_privacidad WHERE id_aviso=NEW.id_aviso FOR SHARE;
 IF s IS DISTINCT FROM 'VIGENTE' THEN RAISE EXCEPTION 'Solo puede presentarse aviso vigente'; END IF;
 IF NEW.direccion_ip IS NULL OR NEW.fecha_redaccion_ip IS NOT NULL THEN
   RAISE EXCEPTION 'La IP se captura en el alta, la minimizacion se aplica despues';
 END IF;
 NEW.fecha_presentacion:=clock_timestamp();
 RETURN NEW;
END $$;
CREATE TRIGGER tr_aviso_presentable BEFORE INSERT ON aviso_presentacion
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_aviso_presentable();

-- Validacion del consentimiento y vinculacion correcta de finalidad/aviso.
-- La FK compuesta asegura pertenencia; trigger revisa si legalmente requiere consentimiento.
CREATE FUNCTION lawware.fn_finalidad_consentible()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE v_requiere boolean; v_tipo text;
BEGIN
 SELECT requiere_consentimiento INTO v_requiere FROM lawware.aviso_finalidad
 WHERE id_aviso=NEW.id_aviso AND id_finalidad=NEW.id_finalidad FOR SHARE;
 IF v_requiere IS DISTINCT FROM true THEN
   RAISE EXCEPTION 'No registrar consentimiento para finalidad inexistente/no consentible';
 END IF;
 SELECT tipo_evento INTO v_tipo FROM lawware.consentimiento WHERE id_consentimiento=NEW.id_consentimiento;
 IF v_tipo='REVOCACION' AND NEW.autorizado THEN
   RAISE EXCEPTION 'Un evento de revocacion no puede autorizar una finalidad';
 END IF;
 NEW.fecha_decision:=clock_timestamp();
 RETURN NEW;
END $$;
CREATE TRIGGER tr_finalidad_consentible BEFORE INSERT ON consentimiento_finalidad
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_finalidad_consentible();

-- Contiene exactamente las mismas finalidades consentibles ya declaradas; no obliga
-- a autorizar las opcionales. Validar completitud de elecciones desde servicio de privacidad.


-- Congelar la pertenencia al modulo al existir contenido publicado.
CREATE FUNCTION lawware.fn_bloquear_reubicacion()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE hay_publicado boolean;
BEGIN
 IF NEW.id_modulo IS DISTINCT FROM OLD.id_modulo THEN
   IF TG_TABLE_NAME='leccion' THEN
     SELECT EXISTS(SELECT 1 FROM lawware.leccion_version WHERE id_leccion=OLD.id_leccion AND fecha_publicacion IS NOT NULL)
       INTO hay_publicado;
   ELSIF TG_TABLE_NAME='dilema' THEN
     SELECT EXISTS(SELECT 1 FROM lawware.dilema_version WHERE id_dilema=OLD.id_dilema AND fecha_publicacion IS NOT NULL)
       INTO hay_publicado;
   ELSE
     SELECT EXISTS(SELECT 1 FROM lawware.evaluacion_version WHERE id_evaluacion=OLD.id_evaluacion AND fecha_publicacion IS NOT NULL)
       INTO hay_publicado;
   END IF;
   IF hay_publicado THEN RAISE EXCEPTION 'No cambiar modulo de contenido con versiones publicadas'; END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER tr_no_reubicar_leccion BEFORE UPDATE OF id_modulo ON leccion
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_bloquear_reubicacion();
CREATE TRIGGER tr_no_reubicar_dilema BEFORE UPDATE OF id_modulo ON dilema
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_bloquear_reubicacion();
CREATE TRIGGER tr_no_reubicar_evaluacion BEFORE UPDATE OF id_modulo ON evaluacion
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_bloquear_reubicacion();

-- Capturar valores del personaje en el borrador, no confiar en snapshot cliente.
CREATE FUNCTION lawware.fn_snapshot_personaje()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
BEGIN
 SELECT p.nombre,p.descripcion,p.imagen_referencia
 INTO NEW.nombre_snapshot,NEW.descripcion_snapshot,NEW.imagen_snapshot
 FROM lawware.personaje p WHERE p.id_personaje=NEW.id_personaje;
 IF NOT FOUND THEN RAISE EXCEPTION 'Personaje inexistente'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER tr_snapshot_personaje BEFORE INSERT OR UPDATE OF id_personaje ON dilema_version_personaje
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_snapshot_personaje();

-- Consentimiento posterior a presentacion documentada (sin exigir consentir toda finalidad).
CREATE FUNCTION lawware.fn_consentimiento_posterior()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE f timestamptz; u uuid;
BEGIN
 NEW.fecha_evento:=clock_timestamp();
 SELECT fecha_presentacion,id_usuario INTO f,u FROM lawware.aviso_presentacion
 WHERE id_presentacion=NEW.id_presentacion AND id_aviso=NEW.id_aviso FOR SHARE;
 IF NOT FOUND OR NEW.fecha_evento<f THEN RAISE EXCEPTION 'Consentimiento anterior a la presentacion del aviso'; END IF;
 IF u IS NOT NULL AND NEW.id_usuario IS DISTINCT FROM u THEN
   RAISE EXCEPTION 'Usuario del evento distinto del usuario de la presentacion';
 END IF;
 IF NEW.tipo_evento='REVOCACION' AND NEW.id_usuario IS NULL THEN
   RAISE EXCEPTION 'Revocacion requiere usuario identificado';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER tr_consentimiento_posterior BEFORE INSERT ON consentimiento
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_consentimiento_posterior();

-- Auditamos cambios de autorizacion sin registrar tokens ni contrasenas.
CREATE FUNCTION lawware.fn_auditar_rbac()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE v_obj uuid; v_data jsonb;
BEGIN
 IF TG_TABLE_NAME='usuario_rol' THEN
   IF TG_OP='DELETE' THEN
     v_obj:=OLD.id_usuario_rol;
     v_data:=jsonb_build_object('id_usuario',OLD.id_usuario,'id_rol',OLD.id_rol);
   ELSE
     v_obj:=NEW.id_usuario_rol;
     v_data:=jsonb_build_object('id_usuario',NEW.id_usuario,'id_rol',NEW.id_rol);
   END IF;
 ELSE
   v_obj:=NULL;
   IF TG_OP='DELETE' THEN
     v_data:=jsonb_build_object('id_rol',OLD.id_rol,'id_permiso',OLD.id_permiso);
   ELSE
     v_data:=jsonb_build_object('id_rol',NEW.id_rol,'id_permiso',NEW.id_permiso);
   END IF;
 END IF;
 INSERT INTO lawware.auditoria(id_usuario_actor,accion,tipo_entidad,id_objeto,resultado,datos_contexto)
 VALUES(lawware.fn_app_user_id(),TG_OP,TG_TABLE_NAME,v_obj,'EXITO',v_data);
 RETURN NULL;
END $$;
CREATE TRIGGER tr_auditar_usuario_rol AFTER INSERT OR UPDATE OR DELETE ON usuario_rol
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_rbac();
CREATE TRIGGER tr_auditar_rol_permiso AFTER INSERT OR UPDATE OR DELETE ON rol_permiso
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_auditar_rbac();


-- No crear avance/sesion/intento contra versiones en borrador o retiradas.
CREATE FUNCTION lawware.fn_solo_version_publicada()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE s text;
BEGIN
 IF TG_TABLE_NAME='avance_leccion' THEN
   SELECT estado INTO s FROM lawware.leccion_version WHERE id_leccion_version=NEW.id_leccion_version FOR SHARE;
 ELSIF TG_TABLE_NAME='sesion_dilema' THEN
   SELECT estado INTO s FROM lawware.dilema_version WHERE id_dilema_version=NEW.id_dilema_version FOR SHARE;
 ELSE
   SELECT estado INTO s FROM lawware.evaluacion_version WHERE id_evaluacion_version=NEW.id_evaluacion_version FOR SHARE;
 END IF;
 IF s IS DISTINCT FROM 'PUBLICADA' THEN RAISE EXCEPTION 'Solo puede iniciarse actividad en version publicada'; END IF;
 IF TG_TABLE_NAME='sesion_dilema' THEN
   SELECT id_nodo INTO NEW.id_nodo_actual FROM lawware.nodo_dilema
   WHERE id_dilema_version=NEW.id_dilema_version AND es_inicial;
   IF NEW.id_nodo_actual IS NULL THEN RAISE EXCEPTION 'Dilema sin nodo inicial'; END IF;
   NEW.estado:='EN_PROGRESO';
   NEW.fecha_fin:=NULL;
   NEW.fecha_inicio:=clock_timestamp();
 ELSIF TG_TABLE_NAME='intento_evaluacion' THEN
   -- Ni calificacion ni estado se reciben del cliente.
   NEW.estado:='EN_PROGRESO';
   NEW.puntuacion_obtenida:=0;
   NEW.fecha_inicio:=clock_timestamp();
   NEW.fecha_fin:=NULL;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER tr_avance_version_publicada BEFORE INSERT ON avance_leccion
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_solo_version_publicada();
CREATE TRIGGER tr_sesion_version_publicada BEFORE INSERT ON sesion_dilema
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_solo_version_publicada();
CREATE TRIGGER tr_intento_version_publicada BEFORE INSERT ON intento_evaluacion
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_solo_version_publicada();

-- Cierre del intento solo cuando todas las preguntas fueron respondidas.
CREATE FUNCTION lawware.fn_validar_cierre_intento()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE total int; respondidas int;
BEGIN
 IF OLD.id_usuario IS DISTINCT FROM NEW.id_usuario OR
    OLD.id_evaluacion_version IS DISTINCT FROM NEW.id_evaluacion_version OR
    OLD.puntuacion_obtenida IS DISTINCT FROM NEW.puntuacion_obtenida THEN
   -- La puntuacion solo cambia desde fn_sumar_intento; esa funcion es SECURITY DEFINER,
   -- por lo que su UPDATE tambien pasa aqui. Se evita intentar proteger puntuacion
   -- con GUC modificable por SQL; permisos de columna prohíben UPDATE manual.
   IF OLD.id_usuario IS DISTINCT FROM NEW.id_usuario OR
      OLD.id_evaluacion_version IS DISTINCT FROM NEW.id_evaluacion_version THEN
     RAISE EXCEPTION 'No cambiar propietario o version de un intento';
   END IF;
 END IF;
 IF OLD.estado <> 'EN_PROGRESO' AND NEW.estado IS DISTINCT FROM OLD.estado THEN
   RAISE EXCEPTION 'No reabrir intentos cerrados';
 END IF;
 IF OLD.estado='EN_PROGRESO' AND NEW.estado='FINALIZADO' THEN
   SELECT count(*) INTO total FROM lawware.pregunta WHERE id_evaluacion_version=NEW.id_evaluacion_version;
   SELECT count(*) INTO respondidas FROM lawware.respuesta_intento WHERE id_intento=NEW.id_intento;
   IF total<>respondidas THEN RAISE EXCEPTION 'Faltan preguntas por responder antes de finalizar'; END IF;
   IF NEW.fecha_fin IS NULL THEN RAISE EXCEPTION 'Finalizacion necesita fecha_fin'; END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER tr_cerrar_intento BEFORE UPDATE ON intento_evaluacion
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_validar_cierre_intento();

-- Recorrido secuencial de decisiones en la misma version y rama del usuario.
CREATE FUNCTION lawware.fn_validar_ruta_decision()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE v_estado text; v_actual uuid; v_inicio uuid; v_origen uuid; v_version uuid; v_siguiente int;
BEGIN
 SELECT estado,id_nodo_actual,id_dilema_version
 INTO v_estado,v_actual,v_version FROM lawware.sesion_dilema
 WHERE id_sesion_dilema=NEW.id_sesion_dilema FOR UPDATE;
 IF v_estado IS DISTINCT FROM 'EN_PROGRESO' THEN RAISE EXCEPTION 'Sesion no activa'; END IF;
 SELECT id_nodo_origen INTO v_origen FROM lawware.opcion_decision WHERE id_opcion=NEW.id_opcion;
 IF v_actual IS NULL THEN
   SELECT id_nodo INTO v_inicio FROM lawware.nodo_dilema
   WHERE id_dilema_version=v_version AND es_inicial;
   v_actual:=v_inicio;
 END IF;
 IF v_origen IS DISTINCT FROM v_actual THEN RAISE EXCEPTION 'Decision fuera de la rama actual'; END IF;
 SELECT COALESCE(max(secuencia),0)+1 INTO v_siguiente
 FROM lawware.decision_usuario_dilema WHERE id_sesion_dilema=NEW.id_sesion_dilema;
 IF NEW.secuencia<>v_siguiente THEN RAISE EXCEPTION 'Secuencia de decisiones invalida'; END IF;
 NEW.fecha_seleccion:=clock_timestamp();
 RETURN NEW;
END $$;
CREATE TRIGGER tr_validar_ruta BEFORE INSERT ON decision_usuario_dilema
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_validar_ruta_decision();

CREATE FUNCTION lawware.fn_avanzar_ruta_decision()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,lawware,pg_temp AS $$
DECLARE v_destino uuid; v_final boolean;
BEGIN
 SELECT od.id_nodo_destino,nd.es_final INTO v_destino,v_final
 FROM lawware.opcion_decision od
 JOIN lawware.nodo_dilema nd ON nd.id_nodo=od.id_nodo_destino
 WHERE od.id_opcion=NEW.id_opcion;
 UPDATE lawware.sesion_dilema
 SET id_nodo_actual=v_destino,
     estado=CASE WHEN v_final THEN 'COMPLETADA' ELSE 'EN_PROGRESO' END,
     fecha_fin=CASE WHEN v_final THEN clock_timestamp() ELSE NULL END
 WHERE id_sesion_dilema=NEW.id_sesion_dilema;
 RETURN NULL;
END $$;
CREATE TRIGGER tr_avanzar_ruta AFTER INSERT ON decision_usuario_dilema
 FOR EACH ROW EXECUTE FUNCTION lawware.fn_avanzar_ruta_decision();

COMMIT;
