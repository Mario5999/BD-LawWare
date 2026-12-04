-- LawWare v2.1: consultas de reconstruccion.
-- Ejecutar SOLO con un usuario de revision autorizado, no con lawware_app.
-- Sustituir los UUID de ejemplo por identificadores del caso concreto.

-- 1. Secuencia completa de privacidad del titular: aviso -> decisiones -> revocaciones.
PREPARE traza_privacidad(uuid) AS
SELECT
  c.id_consentimiento,
  c.id_usuario,
  p.id_sesion_registro,
  p.id_correlacion,
  a.version AS version_aviso,
  a.tipo_aviso,
  a.hash_contenido,
  p.fecha_presentacion,
  c.fecha_evento,
  c.tipo_evento,
  c.id_evento_origen,
  c.mecanismo,
  c.hash_evidencia,
  f.codigo AS finalidad_codigo,
  cf.autorizado,
  cf.fecha_decision
FROM lawware.consentimiento c
JOIN lawware.aviso_presentacion p
  ON p.id_presentacion=c.id_presentacion AND p.id_aviso=c.id_aviso
JOIN lawware.aviso_privacidad a ON a.id_aviso=c.id_aviso
JOIN lawware.consentimiento_finalidad cf
  ON cf.id_consentimiento=c.id_consentimiento AND cf.id_aviso=c.id_aviso
JOIN lawware.finalidad_tratamiento f ON f.id_finalidad=cf.id_finalidad
WHERE c.id_usuario=$1
ORDER BY c.fecha_evento, c.id_consentimiento, cf.id_finalidad;
-- EXECUTE traza_privacidad('UUID-REAL-DEL-TITULAR');

-- 2. Auditoria para un flujo (mismo id_correlacion entre HTTP y BD).
PREPARE traza_correlacion(uuid) AS
SELECT
  id_auditoria, fecha_evento, id_correlacion, id_peticion,
  id_usuario_actor, id_usuario_afectado, tipo_actor,
  rol_sesion_db, servicio_origen,
  accion, tipo_entidad, id_objeto, resultado,
  estado_anterior, estado_nuevo, codigo_error, datos_contexto
FROM lawware.auditoria
WHERE id_correlacion=$1
ORDER BY fecha_evento,id_auditoria;
-- EXECUTE traza_correlacion('UUID-REAL-DEL-FLUJO');

-- 3. Verificar sellos de eventos; cada fila debe informar TRUE.
SELECT
  c.id_consentimiento, c.tipo_evento,
  c.hash_evidencia IS NOT NULL AS sellado,
  lower(btrim(c.hash_evidencia)) IS NOT DISTINCT FROM
    lawware.fn_hash_evidencia_calculado(c.id_consentimiento) AS sello_coincide
FROM lawware.consentimiento c
ORDER BY c.fecha_evento DESC;

-- IMPORTANTE: no inferir una preferencia actual solo del ultimo evento sin resolver
-- conflictos entre decisiones de distintas versiones de aviso y finalidades.
DEALLOCATE traza_privacidad;
DEALLOCATE traza_correlacion;
