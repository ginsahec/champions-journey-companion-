# Migraciones Supabase de Champion's Journey Companion

## Organización

Las futuras migraciones SQL se guardarán en `supabase/migrations/` y se nombrarán `YYYYMMDDHHMMSS_descripcion.sql` (marca temporal UTC de 14 dígitos y descripción en minúsculas con guiones bajos). Se incorporarán en orden cronológico, con cambios pequeños, revisables y sin reescribir migraciones ya aplicadas. `.gitkeep` mantiene el directorio vacío hasta que exista una primera migración; no es una migración SQL.

## Entornos DEV y producción

DEV es el entorno de desarrollo y pruebas, aislado de producción. Producción contiene los datos y partidas reales y exige controles adicionales. Ningún workflow de este repositorio enlaza proyectos remotos ni aplica cambios a bases de datos. La validación CI revisa nombres y contenido de archivos SQL; solo ejecuta `supabase db lint --local` si ya existe un entorno local Supabase PostgreSQL inicializado y operativo. No inicia bases de datos ni aplica migraciones.

## Revisión y aprobación

1. Preparar una migración propuesta en una rama `feature/*` y documentar el objetivo, impacto, dependencias y reversión.
2. Revisar el SQL, la compatibilidad con el juego y la seguridad (incluidas políticas RLS) mediante Pull Request.
3. Ejecutar comprobaciones automatizadas y pruebas controladas en DEV con aprobación previa para cualquier cambio en su base de datos.
4. Obtener revisión y aprobación explícita antes de planificar cualquier despliegue.
5. **Está prohibido ejecutar migraciones en producción sin autorización explícita.** La aprobación de un Pull Request por sí sola no autoriza el despliegue en producción.

No se deben introducir credenciales de Supabase en este workflow, ni ejecutar `supabase db push`, ni migraciones remotas. Respetar `AGENTS.md`.
