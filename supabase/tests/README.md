# Manifiesto independiente de Companion: preparación (sin ejecución)

## Estado
Herramientas preparadas. **No existe todavía un `expected_schema.json` verificado**, ni se ha ejecutado una restauración. No autorizar aún.

## Fuente independiente
Ejecutar `extract_schema_manifest.sql` con el rol de auditoría de producción, exclusivamente en modo lectura, y guardar el resultado como artefacto confidencial de GitHub Actions (1 día). No incluir URI, contraseñas ni datos de partidas. El JSON puede contener definiciones internas de funciones y RLS: revisar antes de incorporarlo a un repositorio público.

## Comparación
Ejecutar EXACTAMENTE el mismo extractor sobre la instancia Supabase local restaurada y comparar:

`python3 compare_schema_manifest.py expected_schema.json restored_schema.json`

Salida 0: igualdad de objetos; salida 1: diferencias; salida 2: manifiesto inválido o inventario fuente inesperado.

El comparador contrasta tablas, columnas, restricciones, índices, políticas, funciones y triggers por definición individual. No usa la migración V2 para generar la referencia esperada.

## Integración en workflows
1. Workflow de auditoría `workflow_dispatch` en entorno `supabase-audit` con credencial de solo lectura. Ejecutar extractor mediante `psql -X -q -t -A -v ON_ERROR_STOP=1 --dbname="$SUPABASE_PROD_AUDIT_DB_URL" -f extract_schema_manifest.sql > expected_schema.json`. No imprimir el JSON.
2. Descargar artefacto en entorno de revisión autorizado. Validar su inventario, redacción y SHA-256. Publicar solo si se decide que su contenido puede ser público; si no, almacenarlo en artefacto restringido y pasar por canal seguro al workflow local.
3. Workflow local: arrancar Supabase sin credenciales remotas; ejecutar extractor sobre localhost; comparar contra referencia independiente; fallar cerrado si no existe referencia.
4. Adicionalmente verificar privilegios efectivos (`anon`, `authenticated`, `PUBLIC`, roles heredados), propietarios, RLS con dos usuarios y compatibilidad de versión. La igualdad de definiciones NO acredita seguridad funcional.
5. No automatizar DEV -> PROD hasta resolver la línea base de producción, las pruebas y las aprobaciones.

## Limitaciones
- Las definiciones `pg_get_functiondef` pueden variar por versión, formato o propietario; cualquier diferencia debe investigarse, nunca ignorarse automáticamente.
- `pg_get_indexdef` puede incluir diferencias de nombres o esquemas; no normalizar sin revisión.
- No se incluyen GRANT/REVOKE ni propiedad en la comparación de definiciones: auditar permisos por separado.
- Los resultados de `pg_catalog` son estructurales, no contienen registros de partidas.
