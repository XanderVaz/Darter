# Asistente de IA dentro de Darter

Ábrelo con el botón ✨ del **borde derecho** de la ventana (siempre visible), con **Ctrl+Shift+L** (también funciona con el cursor dentro del editor) o desde la paleta de comandos.

## Proveedores
Elige el proveedor y el modelo en los dos selectores de la parte superior del panel. Cada proveedor guarda su propia clave, modelo y consentimiento.

| Proveedor | API | Dónde crear la clave |
|---|---|---|
| Anthropic (Claude) | nativa | console.anthropic.com/settings/keys |
| Google Gemini | compatible con OpenAI | aistudio.google.com/apikey |
| Qwen · Alibaba Cloud (internacional / China) | compatible con OpenAI | Model Studio (cada región tiene su propia clave) |
| DeepSeek | compatible con OpenAI | platform.deepseek.com/api_keys |
| OpenAI | compatible con OpenAI | platform.openai.com/api-keys |
| Mistral · Groq · xAI (Grok) | compatible con OpenAI | consolas de cada servicio |
| OpenRouter | compatible con OpenAI | openrouter.ai/keys (cientos de modelos con una sola clave) |
| Ollama · LM Studio (locales) | compatible con OpenAI | **no necesitan clave**, nada sale de tu equipo |
| Otro | compatible con OpenAI | escribe la URL base de cualquier servicio compatible |

Los nombres de modelo cambian con frecuencia: usa **Modelo → Actualizar lista de modelos** para ver los que tu cuenta tiene disponibles, o **Escribir otro modelo…**.

> **Claude:** se conecta con una API key de la consola de Anthropic, no con tu cuenta de claude.ai (Anthropic no permite que apps de terceros usen el inicio de sesión de los planes Free, Pro o Max). La API key se paga por uso, aparte de tu suscripción.

> **Herramientas (tool calling):** el asistente necesita modelos que soporten llamadas a herramientas. Si un modelo no las soporta verás un error 400; elige otro. En modelos locales usa uno con soporte (p. ej. Qwen3 o Llama 3.1 en Ollama).

## Qué puede hacer
Solo trabaja con el **proyecto abierto** (nuevo o existente). Sus herramientas no pueden salir de esa carpeta:
- Listar, leer y buscar en tus archivos.
- Editar, crear, sobrescribir y eliminar archivos → **tú los apruebas** viendo el diff (menú ⋮ → "Aplicar ediciones sin preguntar" para ediciones; eliminar y ejecutar comandos siempre piden permiso).
- Consultar los errores del analizador de Dart y corregirlos.
- Ejecutar comandos del proyecto (`flutter pub add`, `flutter analyze`, `flutter test`…): los de solo lectura corren directo; el resto pide aprobación. Hay comandos destructivos bloqueados.
- **Crear un proyecto nuevo** (con tu aprobación) y trabajar dentro de él.
- "Deshacer el último cambio del asistente" revierte sus ediciones (hasta 50).
- Puedes **cambiar de proveedor en mitad de una conversación**.

## Privacidad y seguridad
- El proveedor solo recibe el contenido de los archivos que el asistente **lee con sus herramientas**, lo que adjuntes con 📎 y una vista general (estructura de carpetas e inicio de `pubspec.yaml`). Con Ollama/LM Studio nada sale de tu equipo.
- Bloqueados para lectura y escritura: `.env*`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.jks`, `*.keystore`, `key.properties`, `local.properties`, `google-services.json`, `GoogleService-Info.plist`, `.npmrc` y `.git/`.
- Las claves se guardan **cifradas con Windows (DPAPI)**; en otros sistemas, sin cifrar.
- Revisa la política de privacidad de cada proveedor antes de usarlo con código confidencial. Nunca subas una API key al repositorio.

## Rendimiento y límites de uso (v23)
- **Gemini y otros planes gratuitos** tienen límites por minuto y por día. El asistente ahora espera y reintenta solo (hasta 5 veces, con cuenta atrás visible) y separa las peticiones para no superar el límite. Si se agota la **cuota diaria**, te lo dice y sugiere cambiar de modelo (uno «lite») o de proveedor.
- **Razonamiento rápido** (menú ⋮, solo Gemini, activado por defecto): los modelos Gemini «piensan» antes de responder y ese pensamiento cuenta dentro del límite de tokens; en rápido responde antes y no se corta. Usa «profundo» solo para tareas difíciles.
- La conversación se mantiene ligera: se recortan los resultados antiguos de herramientas y, si crece demasiado, los turnos más viejos.
- Tras un error aparecen los botones **Reintentar**, **Probar conexión** y **Descartar**.
- Al guardar la clave, Darter lista tus modelos y elige uno disponible si el predeterminado no existe en tu cuenta.
- Con **Ollama** el contexto por defecto es corto: súbelo (por ejemplo `OLLAMA_CONTEXT_LENGTH=16384`) o el asistente perderá el hilo.

## Más novedades
- El historial del chat se **guarda por proyecto** y se restaura al reabrirlo (en `%LOCALAPPDATA%\Darter\chats`). «Nuevo chat» lo borra.
- **Preguntar al asistente IA sobre la selección**: clic derecho en el editor, o `Ctrl+Alt+I`.
- Pestañas: `Ctrl+W` cierra, `Ctrl+Tab` / `Ctrl+Shift+Tab` o `Ctrl+PageDown` / `Ctrl+PageUp` cambian de pestaña.
- **Mensaje de commit con IA**: en el panel de Git, el botón ✨ del campo de mensaje lee los cambios preparados (staged) y propone un mensaje en formato Conventional Commits.
- **Arreglar con IA**: cada error o aviso de la pestaña PROBLEMAS tiene un botón ✨ que abre el chat con la petición ya escrita.
