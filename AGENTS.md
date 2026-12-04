# Instrucciones para cambios en la base

- Mantener el SQL ejecutable como fuente de verdad; preservar baseline, evidencia y migraciones históricas.
- La migración v2.1 solo es para una base limpia sin evidencia histórica. No apuntar scripts de prueba a Render ni a producción.
- No debilitar restricciones, triggers ni RLS para hacer pasar pruebas; revisar funciones `SECURITY DEFINER`, propietario y `search_path`.
- Ante cambios, actualizar DBML y comparación de catálogo; explicar cualquier diferencia de representación y ejecutar pruebas relevantes en bases aisladas.
- No registrar secretos ni datos reales; no incluir `.env`, respaldos, clústeres ni logs sin revisar en Git.
- `app.user_id` y demás parámetros de sesión no son identidad fuerte. La autenticación y el aislamiento del pool requieren pruebas del backend real.
- No hacer push ni fusionar sin autorización explícita.
