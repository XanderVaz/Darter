import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import '../services/app_log.dart';
import '../state/ide_state.dart';
import 'chat_tools.dart';
import 'claude_client.dart';
import 'openai_client.dart';
import 'openai_convert.dart';
import 'providers.dart';
import 'secret_store.dart';

const kSystemPrompt = r'''Eres el asistente de programación integrado en Darter, un IDE para Dart y Flutter. Trabajas DENTRO del proyecto que el usuario tiene abierto, y únicamente con él.

REGLAS
1. Alcance: solo el proyecto abierto (nuevo o existente). No propongas ideas, apps, cambios ni refactors ajenos a lo que el usuario pide. Si una petición no tiene relación con el proyecto o con programar en Dart/Flutter, dilo con amabilidad y ofrece ayudar con el proyecto.
2. Antes de modificar algo, inspecciona: usa list_files, search_text y read_file. Nunca inventes el contenido de archivos que no has leído.
3. Cambios mínimos y coherentes con el estilo y la arquitectura existentes. Prefiere edit_file a reescribir archivos completos. No toques archivos que no hagan falta.
4. Después de editar código Dart llama a get_diagnostics y corrige los errores que hayas introducido. Para comprobaciones más amplias usa run_command con "flutter analyze" o "flutter test".
5. Las rutas son relativas a la raíz del proyecto; las herramientas no pueden salir de ella.
6. Los cambios y los comandos pueden requerir la aprobación del usuario. Si algo se rechaza, no insistas: pregunta qué prefiere.
7. No pidas ni reveles secretos (claves, contraseñas, tokens). Los archivos sensibles están bloqueados.
8. Para crear un proyecto nuevo usa create_project; después construye lo que se pidió dentro de él con las herramientas.
9. Responde en el idioma del usuario (por defecto español), de forma concisa: explica qué hiciste y por qué, sin repetir el código completo que ya escribiste en archivos.
10. Si algo es ambiguo, o el cambio es grande o arriesgado, propón primero un plan breve y pregunta antes de ejecutarlo.
11. Eficiencia: cada paso es una petición con límite de uso. Agrupa: si necesitas varios archivos, pide todas las lecturas a la vez (varias llamadas a herramientas en una sola respuesta). No uses list_files para lo que ya aparece en la estructura del contexto. Evita pasos innecesarios y respuestas largas.''';

class ChatItem {
  ChatItem(this.role, this.text, {this.error = false, this.action});
  ChatItem.user(String t) : this('user', t);
  ChatItem.assistant() : this('assistant', '');
  ChatItem.tool(String t) : this('tool', t);
  ChatItem.notice(String t) : this('notice', t);
  ChatItem.approval(PendingAction a) : this('approval', '', action: a);
  final String role;
  String text;
  bool error;
  final PendingAction? action;
}

typedef StreamResult = ({List<Map<String, dynamic>> content, String stop});

/// Conversación con un modelo de IA (Claude, Gemini, Qwen…) + bucle agéntico con las herramientas del proyecto.
class ChatSession extends ChangeNotifier {
  ChatSession(this.s) {
    tools = ChatTools(s);
    _lastRoot = s.root;
    s.addListener(_onState);
  }

  final IdeState s;
  late final ChatTools tools;
  final api = <Map<String, dynamic>>[]; // formato interno = bloques de Anthropic
  final items = <ChatItem>[];
  final toolExtras = <String, dynamic>{}; // datos extra por llamada (p. ej. firmas de pensamiento de Gemini)
  bool busy = false, loaded = false, consent = false, autoApply = false, loadingModels = false, testing = false;
  String phase = 'trabajando…';
  String effort = 'low';
  String? draft;
  bool draftAttach = false;
  DateTime? _lastReq;
  DateTime? _busyAt;
  Timer? _tick;
  String providerId = 'anthropic';
  String? apiKey;
  String model = '';
  String baseUrl = '';
  List<String> modelList = [];
  String error = '';
  int inTok = 0, outTok = 0, cacheTok = 0;
  PendingAction? pending;
  ClaudeClient? _client;
  OpenAiClient? _oclient;
  bool _cancel = false;
  String? _lastRoot;
  Timer? _tm;

  AiProviderDef get def => providerById(providerId);
  int get busySeconds => _busyAt == null ? 0 : DateTime.now().difference(_busyAt!).inSeconds;
  /// Sin proyecto abierto solo se ofrece crear uno; con proyecto, todas las herramientas.
  List<Map<String, dynamic>> get _toolDefs => s.root == null ? [for (final t in kTools) if (t['name'] == 'create_project') t] : kTools;
  bool get hasKey => apiKey != null && apiKey!.isNotEmpty;
  bool get ready => loaded && baseUrl.isNotEmpty && (def.needsKey ? hasKey : true) && (def.local || consent);
  List<String> get menuModels => <String>{if (model.isNotEmpty) model, ...def.suggested, ...modelList}.toList();

  void _onState() {
    if (s.root != _lastRoot) {
      final old = _lastRoot;
      _lastRoot = s.root;
      if (busy) {
        // p. ej. el asistente acaba de crear un proyecto: la conversación continúa en él
        items.add(ChatItem.notice(s.root == null ? 'Proyecto cerrado' : 'Proyecto activo: ${p.basename(s.root!)}'));
      } else {
        _saveHistory(old);
        _loadHistory(s.root);
      }
      notifyListeners();
    }
  }

  void _notifyThrottled() {
    if (_tm != null) return;
    _tm = Timer(const Duration(milliseconds: 60), () {
      _tm = null;
      notifyListeners();
    });
  }

  // ───────── configuración ─────────
  Future<void> init() async {
    if (loaded) return;
    final sp = await SharedPreferences.getInstance();
    providerId = sp.getString('ai.provider') ?? 'anthropic';
    if (kProviders.every((x) => x.id != providerId)) providerId = 'anthropic';
    autoApply = sp.getBool('ai.autoApply') ?? false;
    await _loadProvider(sp);
    _loadHistory(s.root);
    loaded = true;
    notifyListeners();
  }

  Future<void> _loadProvider([SharedPreferences? sp0]) async {
    final sp = sp0 ?? await SharedPreferences.getInstance();
    final id = providerId;
    model = sp.getString('ai.model.$id') ?? (id == 'anthropic' ? sp.getString('ai.model') : null) ?? def.defaultModel;
    baseUrl = sp.getString('ai.baseUrl.$id') ?? def.baseUrl;
    consent = sp.getBool('ai.consent.$id') ?? (id == 'anthropic' ? (sp.getBool('ai.consent') ?? false) : false);
    apiKey = await SecretStore.load(id);
    effort = sp.getString('ai.effort.$id') ?? 'low';
    modelList = [];
    error = '';
  }

  Future<void> setProvider(String id) async {
    if (id == providerId) return;
    cancel();
    final sp = await SharedPreferences.getInstance();
    providerId = id;
    await sp.setString('ai.provider', id);
    await _loadProvider(sp);
    if (items.isNotEmpty) items.add(ChatItem.notice('Proveedor: ${def.name}${ready ? ' · $model' : ''}'));
    notifyListeners();
  }

  /// Guarda la clave (si el proveedor la usa), la URL y el consentimiento del proveedor actual.
  Future<String?> saveSetup(String key, String url) async {
    final d = def;
    final k = key.trim();
    var u = d.baseUrl;
    if (d.editableUrl) {
      u = url.trim();
      if (!(u.startsWith('http://') || u.startsWith('https://'))) return 'La URL debe empezar por http:// o https://';
    }
    if (d.needsKey) {
      if (d.id == 'anthropic' ? (!k.startsWith('sk-ant-') || k.length < 30) : k.length < 10) {
        return d.id == 'anthropic' ? 'La clave debe empezar por «sk-ant-» (créala en console.anthropic.com).' : 'La clave no parece válida.';
      }
    }
    final sp = await SharedPreferences.getInstance();
    if (k.isNotEmpty) {
      if (!await SecretStore.save(providerId, k)) return 'No se pudo guardar la clave de forma segura.';
      apiKey = k;
    }
    baseUrl = u;
    await sp.setString('ai.baseUrl.$providerId', u);
    if (!d.local) {
      consent = true;
      await sp.setBool('ai.consent.$providerId', true);
    }
    error = '';
    notifyListeners();
    return null;
  }

  Future<void> forgetKey() async {
    cancel();
    await SecretStore.clear(providerId);
    apiKey = null;
    notifyListeners();
  }

  Future<void> setBaseUrl(String url) async {
    baseUrl = url.trim();
    (await SharedPreferences.getInstance()).setString('ai.baseUrl.$providerId', baseUrl);
    modelList = [];
    notifyListeners();
  }

  Future<void> setModel(String m) async {
    model = m.trim();
    (await SharedPreferences.getInstance()).setString('ai.model.$providerId', model);
    notifyListeners();
  }

  Future<void> setAutoApply(bool v) async {
    autoApply = v;
    (await SharedPreferences.getInstance()).setBool('ai.autoApply', v);
    notifyListeners();
  }

  Future<void> setEffort(String v) async {
    effort = v;
    (await SharedPreferences.getInstance()).setString('ai.effort.$providerId', v);
    notifyListeners();
  }

  void clearError() {
    error = '';
    notifyListeners();
  }

  /// Si el modelo actual no existe en la cuenta, elige uno disponible (el más reciente «flash» en Gemini).
  Future<void> autoPickModel() async {
    if (modelList.isEmpty || modelList.contains(model)) return;
    String? best;
    for (final m in def.suggested) {
      if (modelList.contains(m)) {
        best = m;
        break;
      }
    }
    if (best == null && providerId == 'gemini') {
      var v = -1.0;
      for (final m in modelList) {
        final mt = RegExp(r'^gemini-(\d+(?:\.\d+)?)-flash$').firstMatch(m);
        final x = mt == null ? null : double.tryParse(mt.group(1)!);
        if (x != null && x > v) {
          v = x;
          best = m;
        }
      }
    }
    if (best != null) {
      await setModel(best);
      items.add(ChatItem.notice('Modelo ajustado a «$best»: el anterior no está disponible en tu cuenta.'));
      notifyListeners();
    }
  }

  Future<void> fetchModels({bool silent = false}) async {
    if (loadingModels) return;
    loadingModels = true;
    error = '';
    notifyListeners();
    try {
      final ids = def.kind == 'anthropic' ? await ClaudeClient.listModels(apiKey ?? '') : await OpenAiClient.listModels(baseUrl, apiKey ?? '', headers: def.headers);
      final bad = RegExp(r'embed|whisper|tts|dall-e|moderation|image|audio|realtime|transcribe|rerank', caseSensitive: false);
      modelList = ids.where((m) => !bad.hasMatch(m)).toList();
      if (modelList.isEmpty && !silent) error = 'El proveedor no devolvió modelos.';
    } on ApiError catch (e) {
      if (!silent) error = e.message;
    } catch (e) {
      if (!silent) error = 'No se pudo obtener la lista de modelos: $e';
    }
    loadingModels = false;
    notifyListeners();
  }

  /// Envía una petición mínima para comprobar clave, URL y modelo, y muestra el resultado.
  Future<String> testConnection() async {
    if (testing) return '';
    testing = true;
    notifyListeners();
    final sw = Stopwatch()..start();
    String r;
    try {
      if (model.trim().isEmpty) {
        r = '✗ Elige un modelo en el menú «Modelo».';
      } else {
        if (def.kind == 'anthropic') {
          final c = ClaudeClient(apiKey ?? '');
          await for (final ev in c.stream({
            'model': model,
            'max_tokens': 16,
            'messages': [
              {'role': 'user', 'content': 'Responde solo: ok'},
            ],
          })) {
            if (ev['type'] == 'message_stop') break;
          }
        } else {
          final c = OpenAiClient(baseUrl, apiKey ?? '', headers: def.headers);
          await for (final ev in c.stream({
            'model': model,
            'messages': [
              {'role': 'user', 'content': 'Responde solo: ok'},
            ],
            def.tokenField: 16,
          })) {
            final ch = ev['choices'];
            if (ch is List && ch.isNotEmpty && (ch.first as Map)['finish_reason'] != null) break;
          }
        }
        r = '✓ Conexión correcta con ${def.name} · $model (${sw.elapsedMilliseconds} ms)';
      }
    } on ApiError catch (e) {
      r = '✗ ${def.name} · $model: ${e.message}';
    } on SocketException catch (e) {
      r = '✗ No se pudo conectar con ${def.name} (${e.message}). Revisa internet, la URL o el firewall.';
    } on TimeoutException {
      r = '✗ ${def.name} no respondió a tiempo.';
    } catch (e) {
      r = '✗ $e';
    }
    testing = false;
    items.add(ChatItem.notice(r));
    AppLog.write('INFO', 'IA prueba: $r');
    notifyListeners();
    return r;
  }

  void newChat() {
    cancel();
    api.clear();
    items.clear();
    toolExtras.clear();
    error = '';
    inTok = outTok = cacheTok = 0;
    _saveHistory();
    notifyListeners();
  }

  Future<String> undo() async {
    final m = await tools.undoLast();
    items.add(ChatItem.notice(m));
    notifyListeners();
    return m;
  }

  void cancel() {
    _cancel = true;
    _client?.cancel();
    _oclient?.cancel();
    final pa = pending;
    if (pa != null && !pa.completer.isCompleted) {
      pa.decision = false;
      pa.completer.complete(false);
    }
  }

  void resolve(PendingAction a, bool ok) {
    a.decision = ok;
    if (!a.completer.isCompleted) a.completer.complete(ok);
    notifyListeners();
  }

  Future<bool> _ask(PendingAction a) async {
    if (autoApply && a.autoOk) {
      a.decision = true;
      return true;
    }
    pending = a;
    items.add(ChatItem.approval(a));
    notifyListeners();
    final ok = await a.completer.future;
    pending = null;
    notifyListeners();
    return ok;
  }

  // ───────── envío y bucle ─────────
  String _rel(String path) => s.root == null ? path : p.relative(path, from: s.root!).replaceAll('\\', '/');

  Future<void> send(String text, {bool attachActive = false}) async {
    final t = text.trim();
    if (busy || t.isEmpty) return;
    if (!ready) {
      error = 'Configura primero el proveedor (clave, URL y consentimiento).';
      notifyListeners();
      return;
    }
    if (model.trim().isEmpty) {
      error = 'Elige un modelo en el menú «Modelo» (puedes usar «Actualizar lista de modelos»).';
      notifyListeners();
      return;
    }
    var content = t;
    var label = t;
    final cur = s.current;
    if (attachActive && cur != null && !cur.isImage) {
      final txt = cur.content.length > 40000 ? '${cur.content.substring(0, 40000)}\n[… truncado …]' : cur.content;
      content += '\n\n[Archivo activo: ${_rel(cur.path)}]\n```\n$txt\n```';
      label += '   📎 ${p.basename(cur.path)}';
    }
    items.add(ChatItem.user(label));
    api.add({'role': 'user', 'content': content});
    await _run();
  }

  /// Repite la última petición que falló (sin duplicar tu mensaje).
  Future<void> retryLast() async {
    if (busy || api.isEmpty || api.last['role'] != 'user') return;
    await _run();
  }

  Future<void> _run() async {
    busy = true;
    _cancel = false;
    error = '';
    phase = 'conectando…';
    _busyAt = DateTime.now();
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => notifyListeners());
    AppLog.write('INFO', 'IA ▶ ${def.name} · $model · ${def.kind == 'anthropic' ? 'api.anthropic.com' : baseUrl}');
    notifyListeners();
    try {
      await _runLoop();
    } on ApiError catch (e) {
      error = '${def.name} · $model\n${e.message}${e.status == 400 && e.message.toLowerCase().contains('tool') ? '\n\nEs posible que este modelo no soporte herramientas (tool calling). Prueba con otro modelo.' : ''}';
      AppLog.write('ERROR', 'IA ✗ ${def.name} · $model · HTTP ${e.status}: ${e.message}');
    } on SocketException catch (e) {
      error = 'No se pudo conectar con ${def.name} (${e.message}). Revisa tu conexión a internet, la URL del servicio o un proxy/firewall.';
      AppLog.write('ERROR', 'IA ✗ conexión: $e');
    } on HandshakeException catch (e) {
      error = 'Falló la conexión segura (TLS) con ${def.name}: ${e.message}';
      AppLog.write('ERROR', 'IA ✗ TLS: $e');
    } on TimeoutException {
      error = '${def.name} no respondió a tiempo. Revisa tu conexión, la URL, la clave o el modelo.';
      AppLog.write('ERROR', 'IA ✗ timeout');
    } catch (e) {
      if (_cancel) {
        items.add(ChatItem.notice('Detenido.'));
      } else {
        error = 'Error: $e';
      }
    } finally {
      busy = false;
      pending = null;
      _client = null;
      _oclient = null;
      _tick?.cancel();
      _tick = null;
      _busyAt = null;
      _saveHistory();
      notifyListeners();
    }
  }

  Future<void> _runLoop() async {
    for (var turn = 0; turn < 30; turn++) {
      if (_cancel) return;
      _compact();
      await _pace();
      if (_cancel) return;
      final item = ChatItem.assistant();
      items.add(item);
      notifyListeners();
      final r = await (def.kind == 'anthropic' ? _streamAnthropic(item) : _streamOpenAI(item));
      if (item.text.trim().isEmpty) items.remove(item);
      var content = r.content;
      if (_cancel || r.stop == 'max_tokens') {
        content = [for (final b in content) if (b['type'] == 'text') b];
        if (r.stop == 'max_tokens' && !_cancel) items.add(ChatItem.notice('La respuesta se cortó por longitud. Pídele que continúe.'));
        if (content.isNotEmpty) api.add({'role': 'assistant', 'content': content});
        return;
      }
      if (content.isEmpty) return;
      api.add({'role': 'assistant', 'content': content});
      if (r.stop != 'tool_use') return;
      final results = <Map<String, dynamic>>[];
      for (final b in content) {
        if (b['type'] != 'tool_use') continue;
        if (_cancel) {
          results.add({'type': 'tool_result', 'tool_use_id': b['id'], 'content': 'Cancelado por el usuario.', 'is_error': true});
          continue;
        }
        final out = await _execTool(b);
        final cap = def.kind == 'anthropic' ? 40000 : 15000;
        var txt = out.text.isEmpty ? '(sin salida)' : out.text;
        if (txt.length > cap) txt = '${txt.substring(0, cap)}\n[… recortado: ${txt.length - cap} caracteres más …]';
        results.add({'type': 'tool_result', 'tool_use_id': b['id'], 'content': txt, if (out.isError) 'is_error': true});
      }
      api.add({'role': 'user', 'content': results});
    }
    items.add(ChatItem.notice('Se alcanzó el límite de pasos de este turno. Escribe «continúa» para seguir.'));
  }

  String _describe(String name, Map input) {
    final path = '${input['path'] ?? ''}';
    switch (name) {
      case 'list_files':
        return '📂 Listando ${path.isEmpty ? 'el proyecto' : path}';
      case 'read_file':
        return '📖 Leyendo $path';
      case 'search_text':
        return '🔎 Buscando «${input['query']}»';
      case 'edit_file':
        return '✏️ Editando $path';
      case 'write_file':
        return '📝 Escribiendo $path';
      case 'delete_file':
        return '🗑 Eliminando $path';
      case 'open_file':
        return '👁 Abriendo $path';
      case 'get_diagnostics':
        return '🩺 Revisando errores del analizador';
      case 'run_command':
        return '⚙️ ${input['command']}';
      case 'create_project':
        return '🆕 Creando el proyecto ${input['name']}';
      default:
        return '🔧 $name';
    }
  }

  Future<ToolResult> _execTool(Map<String, dynamic> b) async {
    final name = '${b['name']}';
    final input = (b['input'] is Map) ? Map<String, dynamic>.from(b['input'] as Map) : <String, dynamic>{};
    final item = ChatItem.tool(_describe(name, input));
    phase = 'ejecutando herramientas…';
    items.add(item);
    notifyListeners();
    final r = input.containsKey('_parse_error') ? ToolResult('Los argumentos de la herramienta llegaron incompletos. Inténtalo de nuevo.', isError: true) : await tools.run(name, input, _ask);
    item.error = r.isError;
    item.text = r.isError ? '⚠ ${r.summary.isEmpty ? item.text : r.summary}' : '✓ ${r.summary.isEmpty ? item.text : r.summary}';
    notifyListeners();
    return r;
  }

  // ───────── Anthropic (API nativa) ─────────
  Future<StreamResult> _streamAnthropic(ChatItem item) async {
    final body = <String, dynamic>{
      'model': model,
      'max_tokens': def.maxTokens,
      'system': [
        {'type': 'text', 'text': kSystemPrompt, 'cache_control': {'type': 'ephemeral'}},
        {'type': 'text', 'text': _context()},
      ],
      'tools': _toolDefs,
      'messages': api,
    };
    final client = ClaudeClient(apiKey!);
    _client = client;
    phase = 'esperando respuesta…';
    final blocks = <int, Map<String, dynamic>>{};
    final jsonBufs = <int, StringBuffer>{};
    var stop = 'end_turn';
    for (var attempt = 0;; attempt++) {
      try {
        await for (final ev in client.stream(body)) {
          if (_cancel) break;
          phase = 'escribiendo…';
          switch (ev['type']) {
            case 'message_start':
              {
                final u = (ev['message']?['usage'] as Map?) ?? const {};
                inTok += (u['input_tokens'] as num?)?.toInt() ?? 0;
                cacheTok += (u['cache_read_input_tokens'] as num?)?.toInt() ?? 0;
                outTok += (u['output_tokens'] as num?)?.toInt() ?? 0;
              }
            case 'content_block_start':
              {
                final idx = (ev['index'] as num).toInt();
                final cb = Map<String, dynamic>.from(ev['content_block'] as Map);
                if (cb['type'] == 'tool_use') {
                  blocks[idx] = {'type': 'tool_use', 'id': cb['id'], 'name': cb['name'], 'input': <String, dynamic>{}};
                  jsonBufs[idx] = StringBuffer();
                } else {
                  blocks[idx] = {'type': 'text', 'text': '${cb['text'] ?? ''}'};
                }
              }
            case 'content_block_delta':
              {
                final idx = (ev['index'] as num).toInt();
                final d = ev['delta'] as Map;
                if (d['type'] == 'text_delta') {
                  final b = blocks[idx];
                  if (b != null) {
                    b['text'] = '${b['text']}${d['text']}';
                    item.text = '${item.text}${d['text']}';
                    _notifyThrottled();
                  }
                } else if (d['type'] == 'input_json_delta') {
                  jsonBufs[idx]?.write(d['partial_json']);
                }
              }
            case 'content_block_stop':
              {
                final idx = (ev['index'] as num).toInt();
                final b = blocks[idx];
                if (b != null && b['type'] == 'tool_use') {
                  final txt = jsonBufs[idx]?.toString() ?? '';
                  try {
                    b['input'] = txt.isEmpty ? <String, dynamic>{} : jsonDecode(txt);
                  } catch (_) {
                    b['input'] = <String, dynamic>{'_parse_error': true};
                  }
                }
              }
            case 'message_delta':
              {
                final d = ev['delta'] as Map?;
                if (d?['stop_reason'] != null) stop = '${d!['stop_reason']}';
                final u = ev['usage'] as Map?;
                outTok += (u?['output_tokens'] as num?)?.toInt() ?? 0;
              }
            case 'error':
              throw ApiError(500, '${(ev['error'] as Map?)?['message'] ?? 'Error del servicio'}');
          }
        }
        break;
      } on ApiError catch (e) {
        if (e.retryable && attempt < 5 && !_cancel) {
          final wait = math.min(60, e.retryAfter ?? (3 << attempt));
          items.add(ChatItem.notice('Servicio ocupado o límite de uso (${e.status}). Reintento ${attempt + 1}/5 en $wait s…'));
          notifyListeners();
          blocks.clear();
          jsonBufs.clear();
          item.text = '';
          stop = 'end_turn';
          await _countdown(wait);
          continue;
        }
        rethrow;
      }
    }
    final content = <Map<String, dynamic>>[];
    for (final i in (blocks.keys.toList()..sort())) {
      final b = blocks[i]!;
      if (b['type'] == 'text') {
        final t = '${b['text'] ?? ''}';
        if (t.trim().isNotEmpty) content.add({'type': 'text', 'text': t});
      } else if (b['type'] == 'tool_use') {
        content.add({'type': 'tool_use', 'id': b['id'], 'name': b['name'], 'input': b['input'] ?? <String, dynamic>{}});
      }
    }
    return (content: content, stop: stop);
  }

  // ───────── API compatible con OpenAI (Gemini, Qwen, DeepSeek, OpenAI, Ollama…) ─────────
  Future<StreamResult> _streamOpenAI(ChatItem item) async {
    final d = def;
    final client = OpenAiClient(baseUrl, apiKey ?? '', headers: d.headers);
    _oclient = client;
    phase = 'esperando respuesta…';
    final text = StringBuffer();
    final calls = <int, Map<String, dynamic>>{};
    var finish = '';
    for (var attempt = 0;; attempt++) {
      final body = <String, dynamic>{
        'model': model,
        'messages': toOpenAiMessages('$kSystemPrompt\n\n${_context()}', api, toolExtras),
        'tools': openAiTools(_toolDefs),
        d.tokenField: d.maxTokens,
        if (d.supportsEffort && effort != 'default') 'reasoning_effort': effort,
        if (d.usage) 'stream_options': {'include_usage': true},
      };
      try {
        await for (final ev in client.stream(body)) {
          if (_cancel) break;
          phase = 'escribiendo…';
          final u = ev['usage'];
          if (u is Map) {
            inTok += (u['prompt_tokens'] as num?)?.toInt() ?? 0;
            outTok += (u['completion_tokens'] as num?)?.toInt() ?? 0;
          }
          final choices = ev['choices'];
          if (choices is! List || choices.isEmpty) continue;
          final ch = choices.first as Map;
          final dl = ch['delta'];
          if (dl is Map) {
            final c = dl['content'];
            if (c is String && c.isNotEmpty) {
              text.write(c);
              item.text = text.toString();
              _notifyThrottled();
            }
            final tcs = dl['tool_calls'];
            if (tcs is List) {
              for (final raw in tcs) {
                if (raw is! Map) continue;
                var idx = (raw['index'] as num?)?.toInt() ?? 0;
                final id = '${raw['id'] ?? ''}';
                final cur = calls[idx];
                if (cur != null && id.isNotEmpty && '${cur['id']}'.isNotEmpty && cur['id'] != id) {
                  idx = calls.keys.fold<int>(0, math.max) + 1; // algunos proveedores repiten el índice
                }
                final e = calls.putIfAbsent(idx, () => {'id': '', 'name': '', 'args': StringBuffer(), 'extra': null});
                if (id.isNotEmpty) e['id'] = id;
                final f = raw['function'];
                if (f is Map) {
                  if (f['name'] != null) e['name'] = '${e['name']}${f['name']}';
                  if (f['arguments'] != null) (e['args'] as StringBuffer).write(f['arguments']);
                }
                if (raw['extra_content'] != null) e['extra'] = raw['extra_content'];
              }
            }
          }
          final fr = ch['finish_reason'];
          if (fr != null) finish = '$fr';
        }
        break;
      } on ApiError catch (e) {
        if (e.retryable && attempt < 5 && !_cancel) {
          final wait = math.min(60, e.retryAfter ?? (3 << attempt));
          items.add(ChatItem.notice('Servicio ocupado o límite de uso (${e.status}). Reintento ${attempt + 1}/5 en $wait s…'));
          notifyListeners();
          text.clear();
          calls.clear();
          item.text = '';
          finish = '';
          await _countdown(wait);
          continue;
        }
        rethrow;
      }
    }
    final content = <Map<String, dynamic>>[];
    if (text.toString().trim().isNotEmpty) content.add({'type': 'text', 'text': text.toString()});
    for (final k in (calls.keys.toList()..sort())) {
      final c = calls[k]!;
      final name = '${c['name']}';
      if (name.isEmpty) continue;
      var id = '${c['id']}'.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
      if (id.isEmpty) id = 'call_${k}_${DateTime.now().microsecondsSinceEpoch}';
      final argsTxt = (c['args'] as StringBuffer).toString();
      dynamic input;
      try {
        input = argsTxt.trim().isEmpty ? <String, dynamic>{} : jsonDecode(argsTxt);
      } catch (_) {
        input = <String, dynamic>{'_parse_error': true};
      }
      if (input is! Map) input = <String, dynamic>{'_parse_error': true};
      if (c['extra'] != null) toolExtras[id] = c['extra'];
      content.add({'type': 'tool_use', 'id': id, 'name': name, 'input': input});
    }
    final hasCalls = content.any((b) => b['type'] == 'tool_use');
    final stop = finish == 'length' ? 'max_tokens' : (hasCalls ? 'tool_use' : 'end_turn');
    return (content: content, stop: stop);
  }

  /// Contexto dinámico del proyecto (cambia en cada petición).
  String _context() {
    final root = s.root;
    if (root == null) {
      return 'CONTEXTO ACTUAL\nNo hay ningún proyecto abierto. La única herramienta disponible es create_project: úsala si el usuario quiere un proyecto nuevo (pregunta el nombre y el tipo si faltan; puedes indicar la carpeta con location). Si no quiere crear uno, pídele que abra una carpeta desde el menú Archivo.';
    }
    final b = StringBuffer('CONTEXTO ACTUAL\nProyecto: ${p.basename(root)} (${s.isFlutter ? 'Flutter' : 'Dart'})\nRaíz: $root\n');
    if (s.gitRepo) b.writeln('Rama Git: ${s.gitBranch} · ${s.gitChanges.length} archivos con cambios');
    final cur = s.current;
    if (cur != null) b.writeln('Archivo activo en el editor: ${_rel(cur.path)}');
    var e = 0, w = 0;
    for (final l in s.diags.values) {
      for (final d in l) {
        if (d.severity == 1) {
          e++;
        } else if (d.severity == 2) {
          w++;
        }
      }
    }
    b.writeln('Analizador: $e errores, $w avisos');
    try {
      b.writeln('\npubspec.yaml (inicio):\n${File(p.join(root, 'pubspec.yaml')).readAsLinesSync().take(45).join('\n')}');
    } catch (_) {}
    b.writeln('\nEstructura (2 niveles):\n${tools.treeText(2, 80)}');
    return b.toString();
  }

  /// Mantiene la conversación ligera: acorta resultados antiguos y, si hace falta, descarta los turnos más viejos.
  void _compact() {
    final limit = def.ctxChars;
    int size() {
      var n = 0;
      for (final m in api) {
        n += jsonEncode(m).length;
      }
      return n;
    }

    if (size() < limit) return;
    for (var i = 0; i < api.length - 6; i++) {
      final c = api[i]['content'];
      if (api[i]['role'] == 'user' && c is List) {
        for (final b in c) {
          if (b is Map && b['type'] == 'tool_result') {
            final t = '${b['content']}';
            if (t.length > 300) b['content'] = '${t.substring(0, 300)}\n[… resultado antiguo recortado …]';
          }
        }
      }
    }
    var dropped = false;
    while (size() > limit) {
      final next = api.indexWhere((m) => m['role'] == 'user' && m['content'] is String, 1);
      if (next < 0) break;
      api.removeRange(0, next);
      dropped = true;
    }
    if (dropped) items.add(ChatItem.notice('Se descartó parte del historial antiguo para mantener la conversación ligera.'));
  }

  /// Pregunta puntual sin herramientas ni historial (p. ej. mensajes de commit).
  Future<String> oneShot(String system, String user, {int maxTokens = 400}) async {
    if (!ready) throw ApiError(0, 'Configura primero un proveedor de IA en el chat (botón ✨).');
    final buf = StringBuffer();
    if (def.kind == 'anthropic') {
      final c = ClaudeClient(apiKey ?? '');
      await for (final ev in c.stream({
        'model': model,
        'max_tokens': maxTokens,
        'system': system,
        'messages': [
          {'role': 'user', 'content': user},
        ],
      })) {
        if (ev['type'] == 'content_block_delta') {
          final d = ev['delta'];
          if (d is Map && d['type'] == 'text_delta') buf.write(d['text']);
        }
      }
    } else {
      final c = OpenAiClient(baseUrl, apiKey ?? '', headers: def.headers);
      await for (final ev in c.stream({
        'model': model,
        'messages': [
          {'role': 'system', 'content': system},
          {'role': 'user', 'content': user},
        ],
        def.tokenField: def.supportsEffort ? math.max(maxTokens, 2000) : maxTokens,
        if (def.supportsEffort) 'reasoning_effort': 'low',
      })) {
        final ch = ev['choices'];
        if (ch is List && ch.isNotEmpty) {
          final dl = (ch.first as Map)['delta'];
          if (dl is Map && dl['content'] is String) buf.write(dl['content']);
        }
      }
    }
    return buf.toString().replaceAll(RegExp(r'^```\w*\s*|\s*```$'), '').trim();
  }

  /// Prepara en el chat la petición de corregir un problema del analizador.
  void askFix(String path, int line, String message) {
    draft = 'Corrige este problema del analizador en ${_rel(path)} (línea $line): $message\nHaz el cambio mínimo y comprueba el resultado con get_diagnostics.';
    draftAttach = false;
    notifyListeners();
  }

  /// Separa las peticiones para no superar el límite por minuto de los planes gratuitos.
  Future<void> _pace() async {
    final gap = def.minGapMs;
    if (gap > 0 && _lastReq != null) {
      final wait = gap - DateTime.now().difference(_lastReq!).inMilliseconds;
      if (wait > 0) {
        phase = 'respetando el límite de peticiones…';
        notifyListeners();
        await Future.delayed(Duration(milliseconds: wait));
      }
    }
    _lastReq = DateTime.now();
  }

  Future<void> _countdown(int secs) async {
    for (var left = secs; left > 0 && !_cancel; left--) {
      phase = 'límite de uso: reintentando en $left s…';
      notifyListeners();
      await Future.delayed(const Duration(seconds: 1));
    }
  }

  /// Prepara una pregunta sobre el código seleccionado (la envía el usuario desde el panel).
  void askAbout(String selection) {
    final cur = s.current;
    final f = cur == null ? '' : _rel(cur.path);
    if (selection.trim().isEmpty) {
      draft = 'Revisa el archivo activo${f.isEmpty ? '' : ' ($f)'} y dime qué mejorarías: ';
      draftAttach = true;
    } else {
      final lang = (cur != null && cur.path.endsWith('.dart')) ? 'dart' : '';
      draft = 'Sobre este código de $f:\n```$lang\n$selection\n```\n';
      draftAttach = false;
    }
    notifyListeners();
  }

  // ───────── historial por proyecto ─────────
  String _histPath(String root) {
    var h = 0x811c9dc5;
    for (final c in root.toLowerCase().codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xFFFFFFFF;
    }
    return p.join(p.dirname(AppLog.dirPath()), 'chats', '${h.toRadixString(16)}.json');
  }

  void _saveHistory([String? root]) {
    final r = root ?? s.root;
    if (r == null) return;
    try {
      final f = File(_histPath(r));
      if (items.isEmpty) {
        if (f.existsSync()) f.deleteSync();
        return;
      }
      final keepApi = jsonEncode(api).length < 400000;
      final data = {
        'v': 1,
        'items': [
          for (final it in items)
            if (it.role != 'approval' && it.role != 'notice') {'r': it.role, 't': it.text, 'e': it.error},
        ],
        if (keepApi) 'api': api,
      };
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode(data));
    } catch (_) {}
  }

  void _loadHistory(String? root) {
    items.clear();
    api.clear();
    toolExtras.clear();
    if (root == null) return;
    try {
      final f = File(_histPath(root));
      if (!f.existsSync()) return;
      final j = jsonDecode(f.readAsStringSync()) as Map;
      for (final it in (j['items'] as List)) {
        final m = it as Map;
        items.add(ChatItem('${m['r']}', '${m['t']}', error: m['e'] == true));
      }
      final a = j['api'];
      if (a is List) {
        for (final m in a) {
          api.add(Map<String, dynamic>.from(m as Map));
        }
      } else if (items.isNotEmpty) {
        items.add(ChatItem.notice('Historial restaurado sin el contexto anterior (era muy grande).'));
      }
    } catch (_) {
      items.clear();
      api.clear();
    }
  }
}
