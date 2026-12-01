import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import '../state/ide_state.dart';

const kTools = <Map<String, dynamic>>[
  {
    'name': 'list_files',
    'description': 'List files and folders of the open project as a tree. Paths are relative to the project root. Hidden and build folders are skipped.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'path': {'type': 'string', 'description': 'Directory relative to the project root. Default "."'},
        'depth': {'type': 'integer', 'description': 'Levels to show (1-4). Default 2'},
      },
    },
  },
  {
    'name': 'read_file',
    'description': 'Read a text file of the project. Optionally read only a line range (1-based, inclusive); ranges are returned with line numbers.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'path': {'type': 'string', 'description': 'File path relative to the project root'},
        'start_line': {'type': 'integer'},
        'end_line': {'type': 'integer'},
      },
      'required': ['path'],
    },
  },
  {
    'name': 'search_text',
    'description': 'Search text (or a regex) across the project files. Returns path:line: text for up to 60 matches.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'query': {'type': 'string'},
        'regex': {'type': 'boolean', 'description': 'Treat query as a regular expression'},
        'include': {'type': 'string', 'description': 'Optional comma-separated globs, e.g. "*.dart, lib/"'},
      },
      'required': ['query'],
    },
  },
  {
    'name': 'edit_file',
    'description': 'Replace exactly one occurrence of old_str with new_str in an EXISTING file. old_str must match exactly (whitespace, indentation) and be unique in the file. Prefer this over write_file for changes.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'path': {'type': 'string'},
        'old_str': {'type': 'string'},
        'new_str': {'type': 'string'},
      },
      'required': ['path', 'old_str', 'new_str'],
    },
  },
  {
    'name': 'write_file',
    'description': 'Create a new file, or fully overwrite an existing one, with the given content. Parent folders are created automatically.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'path': {'type': 'string'},
        'content': {'type': 'string'},
      },
      'required': ['path', 'content'],
    },
  },
  {
    'name': 'delete_file',
    'description': 'Delete a file of the project. Always requires user approval.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'path': {'type': 'string'},
      },
      'required': ['path'],
    },
  },
  {
    'name': 'open_file',
    'description': 'Open a file in the IDE editor for the user, optionally at a given line.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'path': {'type': 'string'},
        'line': {'type': 'integer'},
      },
      'required': ['path'],
    },
  },
  {
    'name': 'get_diagnostics',
    'description': 'Errors and warnings currently reported by the Dart analyzer, for the whole project or for one file. Call it after editing Dart code.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'path': {'type': 'string', 'description': 'Optional file path relative to the project root'},
      },
    },
  },
  {
    'name': 'run_command',
    'description': 'Run a shell command in the project root, e.g. "flutter pub add http", "flutter analyze", "flutter test", "dart run build_runner build". Read-only commands run directly; anything else needs user approval. Output is truncated.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'command': {'type': 'string'},
        'why': {'type': 'string', 'description': 'Short reason, shown to the user'},
      },
      'required': ['command'],
    },
  },
  {
    'name': 'create_project',
    'description': 'Create a NEW Dart or Flutter project next to the current one (or in the default projects folder) and open it in the IDE. Requires user approval. After it succeeds, all file tools work inside the new project.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'name': {'type': 'string', 'description': 'snake_case project name'},
        'kind': {
          'type': 'string',
          'enum': ['flutter_app', 'flutter_package', 'flutter_plugin', 'dart_console', 'dart_package'],
        },
        'org': {'type': 'string', 'description': 'Reverse-domain organization for Flutter apps, e.g. com.example'},
        'location': {'type': 'string', 'description': 'Optional ABSOLUTE parent folder where the project folder is created. Default: next to the current project, or the last used folder. The user approves the final path.'},
      },
      'required': ['name'],
    },
  },
];

class ToolResult {
  ToolResult(this.text, {this.isError = false, this.summary = ''});
  final String text, summary;
  final bool isError;
}

/// Acción que necesita la aprobación del usuario.
class PendingAction {
  PendingAction({required this.kind, required this.title, this.path, this.oldText, this.newText, this.snipOld, this.snipNew, this.detail = '', this.autoOk = false});
  final String kind, title, detail;
  final String? path, oldText, newText, snipOld, snipNew;
  final bool autoOk; // puede aplicarse sin preguntar si el usuario activó «aplicar ediciones automáticamente»
  final completer = Completer<bool>();
  bool? decision;
}

typedef Ask = Future<bool> Function(PendingAction a);

/// Herramientas que Claude puede usar. TODAS están limitadas a la carpeta del proyecto abierto.
class ChatTools {
  ChatTools(this.s);
  final IdeState s;
  DateTime? lastEdit;
  final undoStack = <({String path, String? old})>[];

  static final _sensitive = RegExp(
      r'(^|/)(\.env(\..*)?|[^/]*\.(pem|key|p12|pfx|jks|keystore)|key\.properties|local\.properties|google-services\.json|GoogleService-Info\.plist|\.npmrc|id_rsa[^/]*|\.git/.*)$',
      caseSensitive: false);
  static final _noWrite = RegExp(r'(^|/)(\.git|\.dart_tool|build)(/|$)', caseSensitive: false);
  static final _shellOps = RegExp(r'[;&|<>`$]');
  static final _readOnly = RegExp(r'^((flutter|dart)\s+(analyze|test|--version|doctor)\b|(flutter|dart)\s+pub\s+(get|deps|outdated)\b|git\s+(status|diff|log|branch)\b)', caseSensitive: false);
  static final _blocked = RegExp(
      r'(rm\s+-rf|rmdir\s+/s|\bdel\s+/[sfq]|format\s+[a-z]:|\bshutdown\b|reg\s+delete|\bmkfs\b|curl[^|]*\|\s*(sh|bash|powershell)|iwr[^|]*\|\s*iex|remove-item[^|]*-recurse|\bsudo\b)',
      caseSensitive: false);

  ToolResult _err(String m) => ToolResult(m, isError: true, summary: 'Error');
  ToolResult _rejected() => ToolResult('El usuario RECHAZÓ este cambio. No lo repitas: pregunta qué prefiere.', isError: true, summary: 'Rechazado');
  static String _lf(String t) => t.replaceAll('\r\n', '\n');
  static String _eol(String text, String like) => like.contains('\r\n') ? text.replaceAll('\n', '\r\n') : text;

  String _rel(String full) => p.relative(full, from: s.root!).replaceAll('\\', '/');

  /// Convierte una ruta relativa en absoluta, SOLO si queda dentro del proyecto.
  String? _resolve(String rel) {
    final root = s.root;
    if (root == null) return null;
    final r = rel.trim().replaceAll('\\', '/');
    if (r.isEmpty || r == '.') return root;
    final full = p.normalize(p.isAbsolute(r) ? r : p.join(root, r));
    if (!(norm(full) == norm(root) || p.isWithin(root, full))) return null;
    try {
      if (FileSystemEntity.typeSync(full) != FileSystemEntityType.notFound) {
        final real = FileSystemEntity.isDirectorySync(full) ? Directory(full).resolveSymbolicLinksSync() : File(full).resolveSymbolicLinksSync();
        final realRoot = Directory(root).resolveSymbolicLinksSync();
        if (!(norm(real) == norm(realRoot) || p.isWithin(realRoot, real))) return null;
      }
    } catch (_) {}
    return full;
  }

  Future<ToolResult> run(String name, Map<String, dynamic> a, Ask ask) async {
    try {
      switch (name) {
        case 'list_files':
          return _list(a);
        case 'read_file':
          return _read(a);
        case 'search_text':
          return await _search(a);
        case 'edit_file':
          return await _edit(a, ask);
        case 'write_file':
          return await _write(a, ask);
        case 'delete_file':
          return await _delete(a, ask);
        case 'open_file':
          return _open(a);
        case 'get_diagnostics':
          return await _diag(a);
        case 'run_command':
          return await _cmd(a, ask);
        case 'create_project':
          return await _create(a, ask);
        default:
          return _err('Herramienta desconocida: $name');
      }
    } catch (e) {
      return _err('Error: $e');
    }
  }

  // ───────── lectura ─────────
  String _tree(String start, int depth, int limit) {
    final out = <String>[];
    void walk(String dir, int d, String ind) {
      for (final e in s.listDir(dir)) {
        if (out.length >= limit) return;
        final n = p.basename(e.path);
        if (kHidden.contains(n)) continue;
        final isDir = e is Directory;
        out.add('$ind$n${isDir ? '/' : ''}');
        if (isDir && d < depth) walk(e.path, d + 1, '$ind  ');
      }
    }

    walk(start, 1, '');
    return out.join('\n') + (out.length >= limit ? '\n… (lista truncada)' : '');
  }

  String treeText(int depth, int limit) => s.root == null ? '' : _tree(s.root!, depth, limit);

  ToolResult _list(Map a) {
    if (s.root == null) return _err('No hay un proyecto abierto.');
    final full = _resolve('${a['path'] ?? '.'}');
    if (full == null || !Directory(full).existsSync()) return _err('Carpeta no encontrada o fuera del proyecto.');
    final depth = ((a['depth'] as num?)?.toInt() ?? 2).clamp(1, 4);
    final t = _tree(full, depth, 400);
    return ToolResult(t.isEmpty ? '(vacío)' : t, summary: 'Listó ${_rel(full)}');
  }

  ToolResult _read(Map a) {
    final full = _resolve('${a['path'] ?? ''}');
    if (full == null) return _err('Ruta inválida o fuera del proyecto.');
    final f = File(full);
    if (!f.existsSync()) return _err('El archivo no existe: ${_rel(full)}');
    final rel = _rel(full);
    if (_sensitive.hasMatch(rel)) return _err('Archivo sensible: lectura bloqueada por seguridad.');
    if (f.lengthSync() > 600000) return _err('Archivo demasiado grande (> 600 KB). Usa search_text o un rango de líneas.');
    final raw = s.workingText(full);
    if (raw.contains('\u0000')) return _err('Archivo binario: no se puede leer como texto.');
    final text = _lf(raw);
    final lines = text.split('\n');
    final st = (a['start_line'] as num?)?.toInt();
    final en = (a['end_line'] as num?)?.toInt();
    String body;
    if (st != null || en != null) {
      final from = ((st ?? 1) - 1).clamp(0, lines.length);
      final to = (en ?? lines.length).clamp(from, lines.length);
      body = [for (var i = from; i < to; i++) '${i + 1}\t${lines[i]}'].join('\n');
    } else {
      body = text;
      if (body.length > 60000) body = '${body.substring(0, 60000)}\n[… truncado: usa start_line / end_line para leer el resto …]';
    }
    return ToolResult('<file path="$rel" lines="${lines.length}">\n$body\n</file>', summary: 'Leyó $rel');
  }

  Future<ToolResult> _search(Map a) async {
    final q = '${a['query'] ?? ''}';
    if (q.isEmpty) return _err('La búsqueda está vacía.');
    if (s.root == null) return _err('No hay un proyecto abierto.');
    final hits = await s.search(q, regex: a['regex'] == true, include: '${a['include'] ?? ''}');
    final out = <String>[];
    for (final h in hits) {
      final rel = _rel(h.path);
      if (_sensitive.hasMatch(rel)) continue;
      out.add('$rel:${h.line}: ${h.text.length > 160 ? '${h.text.substring(0, 160)}…' : h.text}');
      if (out.length >= 60) break;
    }
    return ToolResult(
      out.isEmpty ? 'Sin resultados.' : '${out.join('\n')}${hits.length > out.length ? '\n… (${hits.length} coincidencias en total; afina la búsqueda)' : ''}',
      summary: 'Buscó «$q» (${hits.length})',
    );
  }

  Future<ToolResult> _diag(Map a) async {
    if (lastEdit != null && DateTime.now().difference(lastEdit!) < const Duration(seconds: 6)) {
      await Future.delayed(const Duration(milliseconds: 1800)); // deja que el analizador se actualice
    }
    final only = '${a['path'] ?? ''}'.trim();
    String? filter;
    if (only.isNotEmpty) {
      final f = _resolve(only);
      if (f == null) return _err('Ruta inválida o fuera del proyecto.');
      filter = norm(f);
    }
    final out = <String>[];
    var e = 0, w = 0;
    for (final entry in s.diags.entries) {
      if (filter != null && entry.key != filter) continue;
      for (final d in entry.value) {
        if (d.severity > 2) continue;
        if (d.severity == 1) {
          e++;
        } else {
          w++;
        }
        if (out.length < 60) out.add('${_rel(d.path)}:${d.line + 1}:${d.col + 1} [${d.severity == 1 ? 'error' : 'aviso'}] ${d.message}');
      }
    }
    final head = '$e errores, $w avisos.';
    final note = s.lspStatus.contains('✓') ? '' : ' (servidor Dart: ${s.lspStatus.isEmpty ? 'no iniciado' : s.lspStatus})';
    return ToolResult(out.isEmpty ? '$head El analizador no reporta problemas$note.' : '$head\n${out.join('\n')}', summary: 'Diagnósticos: $e errores, $w avisos');
  }

  ToolResult _open(Map a) {
    final full = _resolve('${a['path'] ?? ''}');
    if (full == null || !File(full).existsSync()) return _err('Archivo no encontrado en el proyecto.');
    s.openFile(full, line: (a['line'] as num?)?.toInt());
    return ToolResult('Abierto ${_rel(full)}.', summary: 'Abrió ${_rel(full)}');
  }

  // ───────── escritura (con aprobación) ─────────
  Future<void> _apply(String full, String text, String? oldRaw) async {
    undoStack.add((path: full, old: oldRaw));
    if (undoStack.length > 50) undoStack.removeAt(0);
    final f = File(full);
    await f.parent.create(recursive: true);
    await f.writeAsString(text);
    lastEdit = DateTime.now();
    s.reloadDoc(full, text);
    s.openFile(full);
    s.refresh();
    s.refreshGutter(full);
  }

  Future<String> undoLast() async {
    if (undoStack.isEmpty) return 'No hay cambios de Claude que deshacer.';
    final u = undoStack.removeLast();
    try {
      if (u.old == null) {
        final f = File(u.path);
        if (f.existsSync()) f.deleteSync();
        final i = s.docs.indexWhere((d) => norm(d.path) == norm(u.path));
        if (i >= 0) s.closeDoc(i);
      } else {
        await File(u.path).writeAsString(u.old!);
        s.reloadDoc(u.path, u.old!);
        s.openFile(u.path);
      }
      s.refresh();
      lastEdit = DateTime.now();
      return 'Deshecho: ${_rel(u.path)}';
    } catch (e) {
      return 'No se pudo deshacer: $e';
    }
  }

  String? _writable(Map a, String key) {
    final full = _resolve('${a[key] ?? ''}');
    if (full == null || s.root == null) return null;
    final rel = _rel(full);
    if (_sensitive.hasMatch(rel) || _noWrite.hasMatch(rel)) return null;
    return full;
  }

  Future<ToolResult> _edit(Map a, Ask ask) async {
    final full = _writable(a, 'path');
    if (full == null) return _err('Ruta inválida, fuera del proyecto o protegida.');
    final rel = _rel(full);
    if (!File(full).existsSync()) return _err('No existe $rel. Usa write_file para crear archivos nuevos.');
    final raw = s.workingText(full);
    final old = _lf(raw);
    final o = _lf('${a['old_str'] ?? ''}');
    final n = _lf('${a['new_str'] ?? ''}');
    if (o.isEmpty) return _err('old_str no puede estar vacío.');
    final i = old.indexOf(o);
    if (i < 0) return _err('old_str no se encontró en $rel. Debe coincidir EXACTAMENTE (espacios e indentación). Vuelve a leer el archivo.');
    if (old.indexOf(o, i + 1) >= 0) return _err('old_str aparece más de una vez en $rel. Añade más contexto para que sea único.');
    final updated = old.substring(0, i) + n + old.substring(i + o.length);
    final ok = await ask(PendingAction(kind: 'edit', title: 'Editar $rel', path: full, oldText: old, newText: updated, snipOld: o, snipNew: n, autoOk: true));
    if (!ok) return _rejected();
    await _apply(full, _eol(updated, raw), raw);
    return ToolResult('OK: $rel editado.', summary: 'Editó $rel');
  }

  Future<ToolResult> _write(Map a, Ask ask) async {
    final full = _writable(a, 'path');
    if (full == null) return _err('Ruta inválida, fuera del proyecto o protegida.');
    final rel = _rel(full);
    final content = _lf('${a['content'] ?? ''}');
    final exists = File(full).existsSync();
    final raw = exists ? s.workingText(full) : null;
    final ok = await ask(PendingAction(
      kind: exists ? 'overwrite' : 'create',
      title: '${exists ? 'Sobrescribir' : 'Crear'} $rel',
      path: full,
      oldText: raw == null ? '' : _lf(raw),
      newText: content,
      autoOk: true,
    ));
    if (!ok) return _rejected();
    await _apply(full, raw == null ? content : _eol(content, raw), raw);
    return ToolResult('OK: $rel ${exists ? 'sobrescrito' : 'creado'} (${'\n'.allMatches(content).length + 1} líneas).', summary: '${exists ? 'Sobrescribió' : 'Creó'} $rel');
  }

  Future<ToolResult> _delete(Map a, Ask ask) async {
    final full = _writable(a, 'path');
    if (full == null || !File(full).existsSync()) return _err('Archivo no encontrado, fuera del proyecto o protegido.');
    final rel = _rel(full);
    final raw = s.workingText(full);
    final ok = await ask(PendingAction(kind: 'delete', title: 'Eliminar $rel', path: full, oldText: _lf(raw)));
    if (!ok) return _rejected();
    undoStack.add((path: full, old: raw));
    File(full).deleteSync();
    final i = s.docs.indexWhere((d) => norm(d.path) == norm(full));
    if (i >= 0) s.closeDoc(i);
    lastEdit = DateTime.now();
    s.refresh();
    return ToolResult('OK: $rel eliminado.', summary: 'Eliminó $rel');
  }

  // ───────── comandos y proyectos ─────────
  Future<({int code, String out})> _capture(String cmd, String cwd) async {
    final proc = await Process.start(cmd, [], workingDirectory: cwd, runInShell: true);
    final buf = StringBuffer();
    void add(String t) {
      if (buf.length < 14000) buf.write(t);
    }

    const dec = Utf8Decoder(allowMalformed: true);
    final s1 = proc.stdout.transform(dec).listen(add);
    final s2 = proc.stderr.transform(dec).listen(add);
    int code;
    try {
      code = await proc.exitCode.timeout(const Duration(minutes: 4));
    } on TimeoutException {
      if (Platform.isWindows) {
        Process.run('taskkill', ['/pid', '${proc.pid}', '/T', '/F']);
      } else {
        proc.kill();
      }
      code = -1;
      add('\n[tiempo agotado: el comando se detuvo tras 4 minutos]');
    }
    await Future.wait([s1.asFuture<void>(), s2.asFuture<void>()]).timeout(const Duration(seconds: 3), onTimeout: () => <void>[]);
    var out = buf.toString();
    if (out.length > 12000) out = '${out.substring(0, 12000)}\n[… salida truncada …]';
    return (code: code, out: out.trim());
  }

  Future<ToolResult> _cmd(Map a, Ask ask) async {
    final cmd = '${a['command'] ?? ''}'.trim();
    if (cmd.isEmpty) return _err('Comando vacío.');
    if (s.root == null) return _err('No hay un proyecto abierto.');
    if (_blocked.hasMatch(cmd)) return _err('Comando bloqueado por seguridad.');
    final safe = _readOnly.hasMatch(cmd) && !_shellOps.hasMatch(cmd);
    if (!safe) {
      final why = '${a['why'] ?? ''}'.trim();
      final ok = await ask(PendingAction(kind: 'command', title: 'Ejecutar comando', detail: why.isEmpty ? cmd : '$cmd\n\n$why'));
      if (!ok) return _rejected();
    }
    s.info('Claude ejecuta: $cmd');
    final r = await _capture(cmd, s.root!);
    lastEdit = DateTime.now();
    return ToolResult('exit code ${r.code}\n${r.out}', isError: r.code != 0, summary: '\$ $cmd → ${r.code}');
  }

  Future<ToolResult> _create(Map a, Ask ask) async {
    final name = '${a['name'] ?? ''}'.trim();
    if (!RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(name)) return _err('Nombre inválido: usa snake_case (minúsculas, números y _).');
    final kind = '${a['kind'] ?? 'flutter_app'}';
    final org = '${a['org'] ?? 'com.example'}'.trim();
    final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '.';
    final loc = '${a['location'] ?? ''}'.trim();
    final parent = (loc.isNotEmpty && p.isAbsolute(loc)) ? loc : (s.root != null ? p.dirname(s.root!) : (s.lastDir ?? home));
    final target = p.join(parent, name);
    if (FileSystemEntity.typeSync(target) != FileSystemEntityType.notFound) return _err('Ya existe: $target');
    final (exe, args) = switch (kind) {
      'flutter_package' => ('flutter', ['create', '--template=package', name]),
      'flutter_plugin' => ('flutter', ['create', '--template=plugin', '--org', org, name]),
      'dart_console' => ('dart', ['create', '-t', 'console', name]),
      'dart_package' => ('dart', ['create', '-t', 'package', name]),
      _ => ('flutter', ['create', '--template=app', '--org', org, name]),
    };
    final cmd = '$exe ${args.join(' ')}';
    final ok = await ask(PendingAction(kind: 'create_project', title: 'Crear proyecto «$name»', detail: '$cmd\nUbicación: $target'));
    if (!ok) return _rejected();
    Directory(parent).createSync(recursive: true);
    final r = await _capture(cmd, parent);
    if (r.code != 0) return ToolResult('Falló la creación (código ${r.code}):\n${r.out}', isError: true, summary: 'Falló create_project');
    await s.openProject(target);
    return ToolResult('Proyecto creado y abierto en $target. Las herramientas ahora trabajan dentro de ese proyecto.', summary: 'Creó el proyecto $name');
  }
}
