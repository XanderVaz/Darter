# Darter v25 — reemplaza lib/ y copia distribution/ a la raíz de tu proyecto (NO sobrescribas tu lib/app_info.dart)

Nuevo: «Acerca de» completo (creador, versión, sistema, créditos, licencias), actualizador con
GitHub Releases (descarga, verificación SHA-256, instalación y reinicio), menú Ayuda, atajos de teclado.

IMPORTANTE: edita lib/app_info.dart (tu nombre, tu usuario de GitHub, repositorio, licencia).
Guía de publicación: distribution/RELEASING.md

Nuevo (v14): firma digital — distribution/signing/SIGNING.md (guía), sign-local.ps1, release.yml con firma;
kExpectedSigner en app_info.dart y fila «Firma digital» en Acerca de.

v15: editor mucho más fluido (menos tráfico con el WebView, sin lecturas de disco en cada redibujado,
enfoque del editor reforzado), compilación de Linux en la release, editor de respaldo para Linux.

v16: registro de errores local (Ayuda → Ver registro), fuente/ligaduras/tabulación y zoom (Ctrl+= / Ctrl+- / Ctrl+0),
explorador con arrastrar-y-soltar, copiar/cortar/pegar/duplicar, mostrar en el explorador y terminal aquí,
marcas de Git en el margen del editor, pestañas en rojo si tienen errores, snippets propios.

v17: inspector de widgets y herramientas de Flutter (debug paint, rendimiento…), vista previa de colores,
ayuda de parámetros (firmas), recuperación de cambios sin guardar, búsqueda con incluir/excluir, tareas del proyecto.

v18: verificación de entorno (primer inicio y Ayuda), novedades tras actualizar, tema claro/oscuro según el sistema,
CI en GitHub (distribution/.github/workflows/ci.yml: analiza el proyecto en cada push).

v19: modo ligero del editor, «Reiniciar el editor» y «Diagnóstico del editor» (Ayuda / Ajustes / Ctrl+Shift+P):
mide si los clics y teclas llegan al WebView y cuánto tarda el puente.

v20: CHAT CON CLAUDE (✨ en la barra superior / Ctrl+Shift+L). Necesita una API key de Anthropic.
Lee y edita el proyecto abierto con tu aprobación, ejecuta comandos, crea proyectos nuevos. Guía: distribution/CLAUDE_CHAT.md

v21: ASISTENTE IA MULTI-PROVEEDOR (Claude, Gemini, Qwen, DeepSeek, OpenAI, Mistral, Groq, xAI, OpenRouter, Ollama, LM Studio, otros).
Botón ✨ fijo en el borde derecho, atajos que funcionan dentro del editor, barra superior y riel izquierdo desplazables.
Guía: distribution/AI_CHAT.md

v22: pestañas desplazables (rueda, arrastre, auto-scroll y lista de archivos abiertos); el asistente IA puede crear proyectos sin tener uno abierto; indicador con proveedor/modelo/fase/segundos; «Probar la conexión»; tiempos de espera y errores claros; registro en %LOCALAPPDATA%\Darter\logs.

v23: chat IA más resistente a límites de uso (reintentos con cuenta atrás, ritmo de peticiones, razonamiento rápido en Gemini, contexto ligero, Reintentar), historial por proyecto, «Preguntar al asistente IA» sobre la selección, atajos de pestañas (Ctrl+W, Ctrl+Tab, Ctrl+PageUp/Down), selección automática de modelo disponible.

v24: mensaje de commit generado con IA (panel Git) y botón «Arreglar con IA» en PROBLEMAS.

v25: panel inferior (salida/problemas/terminales) redimensionable y con selección continua de texto.
