> Actualización local: las presentaciones y eventos con titular no nulo exigen que `app.user_id` coincida; este contexto debe proceder del backend autenticado. `lawware_audit_writer` ya no puede insertar directamente. Los eventos de auditoría proceden de triggers; los fallos y lecturas requieren registro externo. Consulte los [hallazgos en LawWare-context](https://github.com/Jesel8D/LawWare-context/blob/main/reports/HALLAZGOS_AUDITORIA.md), disponibles al publicar ese repositorio.

# Integración de LawWare v2.1 con Auth0, Node.js y Render

## Objetivo

Garantizar que el **contexto de identidad**, el secreto de prerregistro y la
correlación de auditoría se establezcan desde el backend. Ninguno debe confiar
ciegamente en campos `id_usuario`, `ip` o `correlation_id` enviados en el cuerpo de
la petición por un navegador.

## Registro del aviso antes de crear cuenta

1. Backend genera `id_sesion_registro` (UUID) y un **token aleatorio de 32 bytes**, convertido a base64url.
2. El token en claro queda solo en una cookie `Secure` y `HttpOnly`, con vencimiento breve. Si frontend y backend comparten sitio (por ejemplo subdominios del mismo dominio) puede usarse `SameSite=Lax/Strict` según el flujo; si están en dominios cruzados Vercel/Render, revisar necesidad de `SameSite=None; Secure`, restricciones actuales de cookies de terceros y defensa CSRF (tokens/Origin). Preferir dominio propio común o sesión gestionada por backend para evitar depender de cookies cross-site.
3. Backend calcula `SHA-256(token)` hexadecimal y guarda el **hash** en `aviso_presentacion.hash_token_vinculacion`; no guarda el token en PostgreSQL.
4. Backend determina la IP desde una capa de proxy de confianza de Render, no desde el JSON del usuario. Configurar explícitamente qué encabezados de proxy se confían.
5. Backend fija `app.request_id`, `app.correlation_id` y `app.service` a valores generados/validados por el servidor.
6. PostgreSQL guarda el aviso vigente y `fecha_presentacion` con reloj de base de datos.
7. En la **misma transacción**, backend inserta un evento `DECISION`, una fila por cada finalidad consentible (permitiendo TRUE y FALSE) y llama `fn_sellar_evento_consentimiento(id,token)`.
8. Si falta alguna finalidad o el sello no coincide, la **transacción completa se revierte**.

## Asociar el prerregistro después de Auth0

Después de validar el Access Token (firma, issuer, audience y vigencia):

- resolver `sub` -> `usuario.auth0_id` -> `id_usuario` interno;
- `BEGIN` usando la misma conexión del pool;
- `set_config('app.user_id', idUsuarioValidado, true)` y contexto de petición;
- leer el token desde la cookie segura del servidor, NO desde un ID público;
- invocar `lawware.fn_vincular_prerregistro(id_presentacion, id_usuario, token)`;
- `COMMIT`, y eliminar la cookie del navegador tras vinculación exitosa;
- `ROLLBACK` ante cualquier error.

La función comprueba el hash del token y el plazo de 24 horas, pero **no valida JWT**.
La identidad fuerte debe establecerse correctamente en Node.js; la variable
`app.user_id` es modificable por SQL y no resiste una conexión comprometida o una
inyección SQL que permita ejecutar sentencias arbitrarias.

## Revocación parcial

El usuario debe estar autenticado. Para cada finalidad se crea un nuevo evento
`REVOCACION` con `id_evento_origen` apuntando al evento `DECISION` sellado
que originalmente la autorizó. Las filas de `consentimiento_finalidad` del
nuevo evento deben indicar `autorizado=false`. Luego se sella el evento con `fn_sellar_evento_consentimiento(id,NULL)`, porque el usuario ya está autenticado.

La base bloquea revocaciones de finalidades no autorizadas o ya revocadas
respecto de la misma decisión. La aplicación todavía debe definir una política
explícita para **consentimientos otorgados posteriormente bajo otras versiones
 del aviso**, antes de calcular un único estado actual.

## Contexto por transacción con node-postgres (`pg`), si es el driver confirmado

```ts
const client = await pool.connect();
try {
  await client.query('BEGIN');
  // Los tres valores se originan o validan en el backend:
  await client.query('SELECT set_config($1,$2,true)', ['app.user_id', userId]);
  await client.query('SELECT set_config($1,$2,true)', ['app.request_id', requestId]);
  await client.query('SELECT set_config($1,$2,true)', ['app.correlation_id', correlationId]);
  await client.query('SELECT set_config($1,$2,true)', ['app.service', 'lawware-api']);

  // Ejecutar aqui INSERT/SELECT parametrizados o funciones autorizadas.
  // NO interpolar entradas sin validar en cadenas SQL.
  await client.query('COMMIT');
} catch (error) {
  await client.query('ROLLBACK');
  // Registrar fallo/denegacion en el logger de seguridad fuera de esta trx;
  // no pasar el JWT, la cookie o datos personales innecesarios.
  throw error;
} finally {
  client.release();
}
```

Este es un patrón de conexión **ilustrativo**. Usar el driver realmente confirmado
por el equipo; no cambiar el proyecto por esta sugerencia.

## Auditoría de fallos y lecturas sensibles

Los triggers de PostgreSQL escriben eventos **confirmados en la misma
transacción**. Un `ROLLBACK` también elimina los logs SQL de esa transacción;
además, no existen triggers de `SELECT` en tablas normales. El backend deberá
registrar independientemente:

- login exitoso/fallido (correlacionar con Auth0),
- acceso denegado `401` / `403`,
- consulta de datos personales sensibles,
- exportaciones de información,
- fallos técnicos de registro de evidencia,
- uso administrativo excepcional,
- cambios de permisos y configuración externos a la base.

Cada evento externo debe incluir `timestamp`, `request_id`, `correlation_id`,
actor/servicio verificado, acción, objeto, resultado y severidad. **Nunca**
registrar tokens, cookies completas, contraseñas o IP innecesarias.

## Render

- Usar PostgreSQL administrado por Render y la conexión interna a través de
  la red privada del proveedor cuando backend y base estén en el mismo entorno.
- Revisar cifrado de almacenamiento, TLS, respaldos y retención según el plan contratado.
- pgAudit está listado entre las extensiones soportadas, pero su disponibilidad
  efectiva, permisos, activación y retención de logs deben comprobarse.
- pgAudit **complementa** los eventos semánticos de LawWare, no los reemplaza.
- No dar acceso al panel de Render ni a credenciales de owner al servicio runtime.

## Fuentes

- https://www.postgresql.org/docs/16/ddl-rowsecurity.html
- https://www.postgresql.org/docs/16/sql-createtrigger.html
- https://www.postgresql.org/docs/16/sql-createfunction.html
- https://cheatsheetseries.owasp.org/cheatsheets/Logging_Cheat_Sheet.html
- https://render.com/docs/postgresql-extensions

## Alcance de la prueba de presentación

El evento `aviso_presentacion` demuestra que el backend registró la **puesta a
disposición** de una versión concreta del aviso. No puede demostrar por sí solo
que la persona lo leyó o comprendió. Para mejorar el valor de la evidencia,
servir en el frontend exactamente el contenido/version/hash almacenados; la
interfaz no debe sustituir silenciosamente el texto por otro.

Si un aviso no tiene finalidades que jurídicamente requieran consentimiento,
la presentación del aviso puede registrarse **sin inventar un evento DECISION**.
