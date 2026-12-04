# LawWare Database

Modelo físico LawWare v2.2. **Estado: validado localmente; no aprobado para producción ni como dictamen jurídico.** La fuente de verdad es el SQL en `sql/`, aplicado en el orden indicado en [validación local](docs/VALIDACION_LOCAL.md). Los baselines históricos se conservan sin cambios; v2.2 incorpora el modelo de usuario, aceptaciones legales, contenido versionado y progreso compartido.

- `sql/baseline/` y `sql/migrations/v2.1/`, `sql/migrations/v2.2/`: esquema, integridad, seguridad y migraciones hacia delante.
- `tests/`: baterías conservadas, fixtures sintéticos y casos independientes de privacidad, seguridad, auditoría y concurrencia.
- `diagrams/`: DBML de las entidades, columnas, PK, FK y unicidad representadas. Los CHECK, defaults, acciones de FK y algunos índices se documentan en SQL y en el [inventario de catálogo](docs/test-results/comparacion_restricciones.json).
- `scripts/validation/`: instalación y comprobaciones reproducibles para el clúster local aislado.
- `docs/test-results/`: resultados anonimizados, manifiesto de evidencia e inventario de restricciones.

La validación final de v2.2 se ejecutó localmente con PostgreSQL 18.1 sobre bases desechables: 38 tablas, 286 columnas y 69 claves foráneas; la comparación de SQL y DBML no reportó diferencias. No se ha verificado la versión, configuración ni capacidades de Render. La migración requiere una base nueva sin historial de privacidad o auditoría; una base existente necesita una migración de datos separada.

La documentación general y las decisiones están en el repositorio hermano [LawWare-context](https://github.com/Jesel8D/LawWare-context). Los contratos de integración están en [LawWare-backend](https://github.com/Jesel8D/LawWare-backend); la interfaz futura está en [LawWare-frontend](https://github.com/Jesel8D/LawWare-frontend). Los repositorios son independientes y no se han publicado los cambios de esta etapa.

## Uso con Docker (desarrollo local)

Para levantar PostgreSQL 18 con el esquema v2.2 listo para conectar tu aplicación local (por ejemplo, con `APP_BASE_URL=http://localhost:3000`), copia `.env.example` a `.env` y ejecuta:

```powershell
docker-compose up -d --build
```

El contenedor escucha únicamente en `127.0.0.1:55439`, crea `lawware_migrador` como propietario del esquema y prepara el rol `lawware_runtime` (con `lawware_app` heredado por defecto y `SET ROLE` habilitado para los roles de servicio). En tu app usa:

```env
APP_BASE_URL=http://localhost:3000
DATABASE_URL=postgresql://lawware_runtime:lawware_runtime_dev@127.0.0.1:55439/lawware?schema=lawware
```

Solo para desarrollo local con datos ficticios; no sustituye la [validación local](docs/VALIDACION_LOCAL.md) sobre clúster aislado ni es apto para Render o producción.
