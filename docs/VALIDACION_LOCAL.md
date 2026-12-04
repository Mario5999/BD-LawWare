# Validación local de LawWare v2.2

El 4 de diciembre de 2026 se ejecutó la secuencia completa v2.2 y las validaciones sobre bases desechables. La ejecución finalizó correctamente con **PostgreSQL 18.1 en Windows**. La comparación de catálogo verificó 38 tablas, 286 columnas, 69 FK, 43 funciones y 75 triggers; no reportó diferencias entre SQL y DBML. La comparación de restricciones declaradas tampoco reportó diferencias. Las muestras y credenciales de prueba son ficticias. No se accedió a Render.

Las ejecuciones reorganizadas del 16 de noviembre de 2026 fueron históricas y usaron PostgreSQL 17.11/v2.1; no sustituyen la última validación v2.2.

Los logs históricos originales y los cuatro documentos originales previos están preservados en `_local/imports/estado_previo/` y en el respaldo verificado. Los documentos originales tenían algunos acentos reemplazados por `?`; esta es una versión legible reconstruida y actualizada, no una copia byte a byte. Los logs en este repositorio son copias con rutas del perfil local anonimizadas; [MANIFIESTO_EVIDENCIA.json](test-results/MANIFIESTO_EVIDENCIA.json) identifica los hashes originales y de las copias.

## Repetir en la máquina de desarrollo

Se necesita PostgreSQL 16 o superior y Python 3; se han probado 17.11 y 18.1 en Windows. El directorio de datos local es `../_local/temporary/pg-local`, fuera de los repositorios. El clúster se configuró con `trust` y escucha únicamente en localhost: mientras esté activo cualquier usuario local puede suplantar un rol. Usarlo solo en una máquina de desarrollo confiable y con datos ficticios; no usarlo para producción.

En PowerShell desde la raíz compartida `LawWare/`:

```powershell
$pgBin = 'C:\Program Files\PostgreSQL\17\bin'
New-Item -ItemType Directory -Force -Path '_local\temporary' | Out-Null
# Solo si el directorio no existe; se requiere PostgreSQL 16+.
# & "$pgBin\initdb.exe" -D '_local\temporary\pg-local' --auth=trust --username=postgres --encoding=UTF8 --no-locale
& "$pgBin\pg_ctl.exe" -D '_local\temporary\pg-local' -l '_local\temporary\postgres.log' -o '-h 127.0.0.1 -p 55439' start
$env:PGHOST = '127.0.0.1'
$env:PGPORT = '55439'
$env:PYTHONUTF8 = '1'
Set-Location LawWare-database
python scripts/validation/ejecutar_validacion_local.py
# Para guardar un log UTF-8 nuevo fuera del repositorio, en lugar del comando anterior:
# python scripts/validation/capturar_validacion.py --output validacion_nueva.log
Set-Location ..
& "$pgBin\pg_ctl.exe" -D '_local\temporary\pg-local' stop -m fast
```

Los scripts buscan `psql` en `PATH`; `PSQL` puede señalar otro ejecutable local. Si no se encuentra en Windows, se intenta la ruta habitual de PostgreSQL 17. El ejecutor comprueba que el servidor en `127.0.0.1:55439` usa exactamente el directorio esperado **antes de modificarlo**; también rechaza `PGHOSTADDR` no local, `PGSERVICE`, `PGSERVICEFILE` y `PGOPTIONS` para evitar desviaciones de conexión. Crea roles exclusivamente en ese clúster, instala en bases nuevas con `psql -X -v ON_ERROR_STOP=1` y elimina esas bases desechables al finalizar. El migrador local no es superusuario, pero tiene `CREATEROLE` y membresías de prueba para `SET ROLE`. Las cuentas de aplicación no deben usar esa identidad. Las pruebas concurrentes confirman fixtures ficticios en bases separadas y luego las bases se eliminan.

Para reproducirlo en otra computadora, clone este repositorio en una carpeta y cree `_local/temporary/pg-local` como carpeta hermana del clon; instale PostgreSQL y Python localmente, use un puerto 55439 libre y ajuste la ubicación de `pgBin` en los comandos anteriores. En Linux o macOS, use los ejecutables `initdb`, `pg_ctl` y `psql` instalados, ejecute PostgreSQL como usuario no privilegiado y conserve la misma estructura y variables `PGHOST`/`PGPORT`. Esas plataformas aún no se han probado en esta etapa. El ejecutor rechaza cualquier directorio de datos distinto al esperado.

El orden de instalación es `sql/baseline/LawWare_v2_00_esquema.sql`, `LawWare_v2_01_integridad.sql`, `LawWare_v2_02_seguridad_rls.sql`, `sql/migrations/v2.1/01_migracion_trazabilidad_auditoria_v2_1.sql` y `sql/migrations/v2.2/01_migracion_modelo_logico_v2_2.sql`. El ejecutor corre las baterías históricas, las pruebas v2.2, los comparadores y cada caso nuevo individualmente y luego en orden inverso. Ejemplo para un caso individual, una vez instalada la base desechable y configurados `PGHOST`, `PGPORT`, `PGUSER` y `PGDATABASE`:

```powershell
python tests/security/casos_independientes.py --case app_identidad_a
python tests/privacy/casos_independientes.py --case token_incorrecto
python tests/audit/casos_independientes.py --case rbac_actor_correlacion
```

Las carreras de vinculación y revocación admiten `--case vinculo` y `--case revocacion`; requieren cada una una **base vacía independiente** y el login técnico de pruebas preparado por el ejecutor. No ejecutar estos scripts contra una base que se desee conservar.

## Resultados y límites

La ejecución v2.2 finalizó con código 0; el runner creó y eliminó bases de prueba desechables. Incluyó las pruebas de modelo lógico y trazabilidad v2.2, pruebas de roles runtime, suites históricas, comparadores de catálogo/restricciones y casos independientes en orden normal e inverso. Los detalles del inventario de restricciones están en [comparacion_restricciones.json](test-results/comparacion_restricciones.json). Las dos carreras de concurrencia se ejecutan en bases distintas con conexiones separadas bajo READ COMMITTED. Las baterías históricas se conservan como pruebas integradas: algunos controles siguen encadenados, por lo que su independencia individual no está aprobada.

La comparación confirma igualdad de tablas, columnas, nulabilidad, PK, FK y restricciones únicas expresadas en DBML. DBML no expresa todas las restricciones CHECK, defaults, acciones FK, índices no únicos/parciales ni la lógica de funciones y políticas RLS; la ausencia de representación no significa que esos controles falten en SQL. Los comparadores no prueban exhaustivamente cuerpos de funciones ni todas las políticas RLS.

La prueba de contexto manipulado confirma que un cliente con SQL arbitrario puede cambiar `app.user_id`; no se considera un control de identidad fuerte. Se comprobó que un valor fijado para una transacción no persiste tras `ROLLBACK` en la misma conexión de prueba, pero esto no sustituye una prueba con un pool real. La cobertura de los ocho roles es parcial: algunos casos verifican permisos con consultas vacías, aunque progreso y evaluación también se probaron con filas de dos usuarios. Auth0, pool real, logs externos, otras versiones/aislamientos y restauración siguen pendientes.
