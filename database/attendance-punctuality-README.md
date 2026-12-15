# Piloto de puntualidad (PRUEBA) — borrador no desplegable todavía

Los cambios de esta rama no deben publicarse en la rama principal antes de completar y verificar el backend.

- Interfaz: seis niveles, textos aprobados, justificación, bloqueo y autorización administrativa; la primera llegada del día conserva su hora real.
- Propuesta SQL: extender exclusivamente el piloto y agregar restricciones de agenda para PRUEBA, sin alterar cuentas reales. Antes de aplicar, verificar la estructura real y las políticas de acceso vigentes, especialmente el RPC de asistencia y las cuatro tablas restringidas.
- Pendiente: verificar y completar la acción `attendance` del servicio existente `atm-push`, con destinatarios autorizados por el servidor, envío idempotente y notificación de autorización con enlace de asistencia.
- No se ha accedido ni ejecutado ninguna consulta en Supabase durante la preparación de esta rama. Se requiere autorización expresa del propietario antes de consultar o aplicar los cambios. No se deben realizar pruebas que escriban marcaciones reales artificiales.
- Pruebas realizadas: compilación sintáctica JavaScript de los scripts inline y service worker; simulación de 18 casos de límites. No equivalen a pruebas integradas.
- Antes de publicar: comprobar los permisos de los RPC y las políticas RLS con verificación acotada y no destructiva; probar recepción push y recarga sin crear registros ficticios; verificar que el flujo conserve las notificaciones de tareas y la marcación de salida existente.
