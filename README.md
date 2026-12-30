# VV

Apps del proyecto VV (Método DGA). Este repositorio es público: solo código, nunca datos de clientes ni claves privadas.

- `inmobiliaria/`: la app. Con `#ejemplo` funciona con datos inventados; con `#casas` muestra la página pública.
- `casas/`: dirección corta de la página pública.
- `herramientas/comprobar.js`: prueba la app a 390 px antes de publicar.
- `herramientas/publicar.sh`: pone la versión, pasa las comprobaciones y guarda. No deja seguir si falla una norma.
- `base/`: `01` funciones de la app, `02` y `03` reportes. Claude lee los abiertos con `vv.reportes_pendientes()` y los cierra con `vv.cerrar_reporte()`.
- `tipos/`: letras Bricolage Grotesque y Figtree (licencia OFL).
