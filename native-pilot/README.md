# Timbre ATM · receptor Android (piloto)
**Código de preparación, no una APK publicada ni un servicio conectado.**
No modifica la PWA existente ni la asistencia. Solo se vincula con PRUEBA por un código de un solo uso generado por el administrador. Requiere Google Play Services y una vinculación de Firebase Cloud Messaging.

## Aprovisionamiento pendiente
1. Crear/seleccionar un proyecto Firebase autorizado para Automotriz Medina. Registrar Android con el package sv.medina.atm.timbrepilot; descargar google-services.json en app/ (no introducir credenciales privadas en el repositorio).
2. Configurar en el servidor una identidad de envío FCM HTTP v1 mediante secretos privados. La identidad no se incluye en la APK.
3. Implementar y desplegar el endpoint atm-ring-native y la vinculación del administrador. El contrato de API del cliente prevé acciones pair, refresh_token, state y receipt. Pair exige un UUID aleatorio de un uso, con expiración y asociado únicamente a PRUEBA; devuelve device_id y device_key independientes. Las demás acciones validan la capacidad del dispositivo, destinatario activo y ámbito piloto en servidor. No aceptar IDs arbitrarios ni tokens FCM del administrador sin vinculación.
4. El despachador de timbre utiliza un token FCM nativo vinculado y payload de datos de prioridad HIGH: kind=atm-ring, id (UUID), mode=continuous|cycles, expires_ms (epoch en milisegundos), attempt, device_id. TTL limitado a la expiración. No incluir datos de asistencia ni mensajes privados. La alternativa web queda solo cuando aún no haya receptor nativo vinculado.
5. Al abrir ATM en el navegador, la confirmación existente del timbre permanece como fuente de verdad. El receptor comprueba el estado solamente mientras suena. Opcionalmente el servidor envía atm-ring-stop al dispositivo vinculado; el sonido cesa también por caducidad.
6. Compilar con Android Studio/SDK 35, Gradle 8.10.2 y JDK 17. Probar APK piloto en PRUEBA con pantalla bloqueada, sin forzar detención. Comprobar ambos modos, cancelación, expiración, permiso de sonido y casos offline.
 
La notificación del sistema ofrece un canal propio; el modo continuo intenta reproducir el tono con un servicio en primer plano iniciado por FCM de prioridad alta. Android puede limitar ese inicio: el fallback es una notificación de alarma con su propio tono y FLAG_INSISTENT. Ninguna implementación garantiza sonido cuando el equipo está apagado, sin red, forzado a detener o con restricciones de audio del sistema.
