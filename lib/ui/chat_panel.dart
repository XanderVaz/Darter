import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import '../ai/chat_session.dart';
import '../ai/chat_tools.dart';
import '../ai/providers.dart';
import '../ai/secret_store.dart';
import '../state/ide_state.dart';
import '../theme/ide_theme.dart';
import 'common.dart';
import 'diff_view.dart';

const _mono = TextStyle(fontFamily: 'Consolas', fontFamilyFallback: ['Menlo', 'monospace'], fontSize: 12.5, height: 1.4);

class ChatPanel extends StatefulWidget {
  const ChatPanel(this.s, {super.key, required this.onClose});
  final IdeState s;
  final VoidCallback onClose;
  @override
  State<ChatPanel> createState() => _ChatPanelState();
}

class _ChatPanelState extends State<ChatPanel> {
  IdeState get s => widget.s;
  ChatSession get chat => s.chat;
  final _in = TextEditingController();
  final _key = TextEditingController();
  final _url = TextEditingController();
  String? _urlFor;
  final _scroll = ScrollController();
  final _focus = FocusNode();
  bool _attach = false;
  bool _agree = false;
  String _keyErr = '';

  @override
  void initState() {
    super.initState();
    chat.init();
    chat.addListener(_takeDraft);
    WidgetsBinding.instance.addPostFrameCallback((_) => _takeDraft());
  }

  @override
  void dispose() {
    chat.removeListener(_takeDraft);
    _in.dispose();
    _key.dispose();
    _url.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Texto preparado desde el editor («Preguntar al asistente IA…»).
  void _takeDraft() {
    final d = chat.draft;
    if (d == null || !mounted) return;
    chat.draft = null;
    setState(() {
      _in.text = d;
      _in.selection = TextSelection.collapsed(offset: d.length);
      _attach = chat.draftAttach && s.current != null;
    });
    _focus.requestFocus();
  }

  void _toBottom() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });

  void _send([String? text]) {
    final t = (text ?? _in.text).trim();
    if (t.isEmpty || chat.busy) return;
    final attach = _attach;
    _in.clear();
    chat.send(t, attachActive: attach);
    _focus.requestFocus();
  }

  Future<void> _saveSetup() async {
    final err = await chat.saveSetup(_key.text, _url.text);
    setState(() => _keyErr = err ?? '');
    if (err == null) {
      _key.clear();
      await chat.fetchModels(silent: true);
      await chat.autoPickModel();
      chat.testConnection();
    }
  }

  Future<void> _menu(String v) async {
    if (v.startsWith('eff:')) {
      chat.setEffort(v.substring(4));
      return;
    }
    switch (v) {
      case 'auto':
        chat.setAutoApply(!chat.autoApply);
      case 'undo':
        s.info(await chat.undo());
      case 'new':
        chat.newChat();
      case 'test':
        chat.testConnection();
      case 'url':
        {
          final u = await promptText(context, s, 'URL base de la API', initial: chat.baseUrl, hint: 'http://localhost:11434/v1');
          if (u != null) chat.setBaseUrl(u);
        }
      case 'key':
        if (await confirm(context, s, 'API key', '¿Borrar la API key guardada de ${chat.def.name}? Tendrás que pegarla de nuevo para usarlo.', ok: 'Borrar')) chat.forgetKey();
    }
  }

  Future<void> _pickModel(String v) async {
    if (v == '__custom') {
      final m = await promptText(context, s, 'ID del modelo', initial: chat.model, hint: chat.def.defaultModel);
      if (m != null) chat.setModel(m);
    } else if (v == '__fetch') {
      chat.fetchModels();
    } else {
      chat.setModel(v);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: chat,
        builder: (_, __) {
          final t = s.theme;
          return Column(children: [
            _header(t),
            if (chat.loaded) _selectors(t),
            Expanded(child: !chat.loaded ? const Center(child: CircularProgressIndicator(strokeWidth: 2)) : (!chat.ready ? _setup(t) : _messages(t))),
            if (chat.loaded && chat.ready) _inputBar(t),
          ]);
        },
      );

  // ───────── cabecera y selectores ─────────
  Widget _header(IdeTheme t) => Container(
        padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
        child: Row(children: [
          Icon(Icons.auto_awesome, size: 18, color: t.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Asistente IA', style: TextStyle(fontWeight: FontWeight.w700)),
              Text(s.root == null ? 'Sin proyecto abierto' : 'Proyecto: ${p.basename(s.root!)}', overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: t.muted)),
            ]),
          ),
          if (chat.ready)
            PopupMenuButton<String>(
              tooltip: 'Opciones',
              icon: const Icon(Icons.more_vert, size: 18),
              onSelected: _menu,
              itemBuilder: (_) => [
                CheckedPopupMenuItem(value: 'auto', checked: chat.autoApply, child: const Text('Aplicar ediciones sin preguntar')),
                const PopupMenuItem(value: 'undo', child: Text('Deshacer el último cambio del asistente')),
                const PopupMenuItem(value: 'new', child: Text('Nuevo chat')),
                PopupMenuItem(value: 'test', child: Text(chat.testing ? 'Probando conexión…' : 'Probar la conexión')),
                if (chat.def.supportsEffort) ...[
                  const PopupMenuDivider(),
                  CheckedPopupMenuItem(value: 'eff:low', checked: chat.effort == 'low', child: const Text('Razonamiento rápido (recomendado)')),
                  CheckedPopupMenuItem(value: 'eff:default', checked: chat.effort == 'default', child: const Text('Razonamiento normal')),
                  CheckedPopupMenuItem(value: 'eff:high', checked: chat.effort == 'high', child: const Text('Razonamiento profundo (más lento)')),
                ],
                const PopupMenuDivider(),
                if (chat.def.editableUrl) const PopupMenuItem(value: 'url', child: Text('Cambiar la URL del servidor…')),
                if (chat.def.needsKey) const PopupMenuItem(value: 'key', child: Text('Borrar la API key de este proveedor…')),
              ],
            ),
          iconBtn(Icons.close, 'Cerrar el chat', widget.onClose),
        ]),
      );

  Widget _chip(IdeTheme t, IconData i, String label) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(color: t.bg, borderRadius: BorderRadius.circular(8), border: Border.all(color: t.border)),
        child: Row(children: [
          Icon(i, size: 15, color: t.muted),
          const SizedBox(width: 6),
          Expanded(child: Text(label.isEmpty ? '(elige un modelo)' : label, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5))),
          const Icon(Icons.arrow_drop_down, size: 18),
        ]),
      );

  Widget _selectors(IdeTheme t) => Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
        child: Row(children: [
          Expanded(
            child: PopupMenuButton<String>(
              tooltip: 'Proveedor de IA',
              onSelected: chat.setProvider,
              itemBuilder: (_) => [
                for (final d in kProviders)
                  PopupMenuItem(
                    value: d.id,
                    child: Row(children: [
                      Icon(d.id == chat.providerId ? Icons.check : null, size: 16),
                      const SizedBox(width: 8),
                      Expanded(child: Text(d.name, style: const TextStyle(fontSize: 13))),
                      if (d.local) const Text('local', style: TextStyle(fontSize: 11, color: Colors.grey)),
                    ]),
                  ),
              ],
              child: _chip(t, Icons.hub_outlined, chat.def.name),
            ),
          ),
          if (chat.ready) ...[
            const SizedBox(width: 8),
            Expanded(
              child: PopupMenuButton<String>(
                tooltip: 'Modelo',
                onSelected: _pickModel,
                itemBuilder: (_) => [
                  for (final m in chat.menuModels)
                    PopupMenuItem(value: m, child: Row(children: [Icon(m == chat.model ? Icons.check : null, size: 16), const SizedBox(width: 8), Expanded(child: Text(m, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)))])),
                  const PopupMenuDivider(),
                  PopupMenuItem(value: '__fetch', child: Text(chat.loadingModels ? 'Actualizando lista…' : 'Actualizar lista de modelos')),
                  const PopupMenuItem(value: '__custom', child: Text('Escribir otro modelo…')),
                ],
                child: _chip(t, Icons.memory, chat.model),
              ),
            ),
          ],
        ]),
      );

  // ───────── conexión (clave / URL) ─────────
  Widget _note(IdeTheme t, IconData i, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(i, size: 16, color: t.accent),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(fontSize: 12.5, height: 1.4, color: t.text.withAlpha(215)))),
        ]),
      );

  Widget _setup(IdeTheme t) {
    final d = chat.def;
    if (_urlFor != d.id) {
      _urlFor = d.id;
      _url.text = chat.baseUrl;
      _key.clear();
      _keyErr = '';
      _agree = false;
    }
    return ListView(padding: const EdgeInsets.all(18), children: [
      Center(child: Icon(Icons.auto_awesome, size: 36, color: t.accent)),
      const SizedBox(height: 10),
      Text('Conecta ${d.name} con tu proyecto', textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
      const SizedBox(height: 8),
      Text('El asistente podrá leer y editar los archivos del proyecto abierto (con tu aprobación), buscar errores, ejecutar pruebas y crear proyectos nuevos. Trabaja solo dentro del proyecto.', textAlign: TextAlign.center, style: TextStyle(color: t.muted, height: 1.45)),
      const SizedBox(height: 16),
      if (d.note.isNotEmpty) _note(t, Icons.info_outline, d.note),
      if (!d.local) _note(t, Icons.privacy_tip_outlined, 'Los archivos que el asistente lea se envían a ${d.name} para poder responderte. Los archivos sensibles (.env, claves, keystores…) están bloqueados.'),
      if (d.needsKey || d.id == 'custom') _note(t, Icons.lock_outline, SecretStore.encrypted ? 'Tu clave se guarda cifrada con Windows: solo tu usuario puede leerla.' : 'Tu clave se guarda en este equipo sin cifrar.'),
      const SizedBox(height: 4),
      if (d.editableUrl)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: TextField(controller: _url, decoration: InputDecoration(labelText: 'URL base de la API', hintText: d.baseUrl.isEmpty ? 'https://api.ejemplo.com/v1' : d.baseUrl)),
        ),
      if (d.needsKey || d.id == 'custom')
        TextField(
          controller: _key,
          obscureText: true,
          decoration: InputDecoration(labelText: d.needsKey ? 'API key' : 'API key (opcional)', hintText: d.keyPrefix.isEmpty ? null : '${d.keyPrefix}…', errorText: _keyErr.isEmpty ? null : _keyErr),
        )
      else if (_keyErr.isNotEmpty)
        Text(_keyErr, style: const TextStyle(color: Colors.amber, fontSize: 12)),
      if (d.keyUrl.isNotEmpty) Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: () => s.openUrl(d.keyUrl), icon: const Icon(Icons.open_in_new, size: 15), label: const Text('Obtener una API key'))),
      if (!d.local)
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _agree || chat.consent,
          title: Text('Entiendo que el contenido que el asistente lea se enviará a ${d.name}', style: const TextStyle(fontSize: 12.5)),
          onChanged: (v) => setState(() => _agree = v ?? false),
        ),
      const SizedBox(height: 6),
      FilledButton(onPressed: (d.local || _agree || chat.consent) ? _saveSetup : null, child: Text(d.local ? 'Usar este servidor local' : 'Guardar y conectar')),
    ]);
  }

  // ───────── mensajes ─────────
  Widget _empty(IdeTheme t) {
    final tips = s.root == null ? <(String, String, bool)>[
      ('Crear una app de Flutter', 'Crea una app de Flutter nueva llamada ', false),
      ('Crear una app de consola de Dart', 'Crea un proyecto de consola de Dart llamado ', false),
      ('Crear un paquete de Flutter', 'Crea un paquete de Flutter llamado ', false),
    ] : <(String, String, bool)>[
      ('Explica este proyecto', 'Explícame cómo está organizado este proyecto y qué hace cada parte importante.', true),
      ('Encuentra y arregla errores', 'Revisa los errores del analizador y corrígelos con cambios mínimos.', true),
      ('Escribe pruebas', 'Escribe pruebas para el archivo activo y ejecútalas.', true),
      ('Refactoriza el archivo activo', 'Propón y aplica una refactorización segura del archivo activo sin cambiar su comportamiento.', true),
      ('Crear un proyecto nuevo…', 'Quiero crear un proyecto nuevo de Flutter: ', false),
    ];
    return ListView(padding: const EdgeInsets.all(18), children: [
      Text('¿En qué trabajamos${s.root == null ? '' : ' en «${p.basename(s.root!)}»'}?', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      Text(s.root == null ? 'No hay un proyecto abierto. Pídeme crear uno nuevo (te preguntaré lo que falte) o abre una carpeta desde el menú Archivo.' : 'Pídeme cambios, explicaciones o pruebas. Solo trabajo con los archivos de este proyecto.', style: TextStyle(color: t.muted, height: 1.4)),
      const SizedBox(height: 14),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final tip in tips)
          ActionChip(
            label: Text(tip.$1, style: const TextStyle(fontSize: 12.5)),
            onPressed: () {
              if (tip.$3) {
                _send(tip.$2);
              } else {
                _in.text = tip.$2;
                _in.selection = TextSelection.collapsed(offset: _in.text.length);
                _focus.requestFocus();
              }
            },
          ),
      ]),
    ]);
  }

  Widget _messages(IdeTheme t) {
    if (chat.items.isEmpty && !chat.busy) return _empty(t);
    _toBottom();
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.all(12),
      itemCount: chat.items.length + (chat.busy ? 1 : 0),
      itemBuilder: (_, i) {
        if (i == chat.items.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(children: [const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)), const SizedBox(width: 10), Text(chat.pending != null ? 'Esperando tu aprobación…' : '${chat.def.name} · ${chat.phase} ${chat.busySeconds} s', style: TextStyle(fontSize: 12, color: t.muted))]),
          );
        }
        return _item(chat.items[i], t);
      },
    );
  }

  Widget _item(ChatItem it, IdeTheme t) {
    switch (it.role) {
      case 'user':
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            margin: const EdgeInsets.only(bottom: 10, left: 36),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: t.accent.withAlpha(45), borderRadius: BorderRadius.circular(12)),
            child: SelectableText(it.text, style: const TextStyle(fontSize: 13.5, height: 1.4)),
          ),
        );
      case 'assistant':
        return Padding(padding: const EdgeInsets.only(bottom: 10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: _md(it.text, t)));
      case 'tool':
        return Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(it.text, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: it.error ? Colors.amber : t.muted)));
      case 'approval':
        return _approval(it.action!, t);
      default:
        return Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Center(child: Text(it.text, textAlign: TextAlign.center, style: TextStyle(fontSize: 11.5, fontStyle: FontStyle.italic, color: t.muted))));
    }
  }

  // ───────── aprobaciones ─────────
  IconData _kindIcon(String k) => switch (k) {
        'edit' => Icons.edit_outlined,
        'create' || 'overwrite' => Icons.note_add_outlined,
        'delete' => Icons.delete_outline,
        'command' => Icons.terminal,
        _ => Icons.create_new_folder_outlined,
      };

  Widget _snippet(String text, Color c, IdeTheme t) {
    final lines = text.split('\n');
    final shown = lines.take(12).join('\n') + (lines.length > 12 ? '\n… (+${lines.length - 12} líneas)' : '');
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(color: c.withAlpha(28), borderRadius: BorderRadius.circular(6), border: Border.all(color: c.withAlpha(90))),
      child: SelectableText(shown, style: _mono.copyWith(fontSize: 11.5)),
    );
  }

  Widget _approval(PendingAction a, IdeTheme t) {
    final decided = a.decision != null;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: t.bg, borderRadius: BorderRadius.circular(10), border: Border.all(color: decided ? t.border : Colors.amber.withAlpha(170))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(_kindIcon(a.kind), size: 16, color: Colors.amber),
          const SizedBox(width: 8),
          Expanded(child: Text(a.title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13))),
        ]),
        if (a.kind == 'edit' && a.snipOld != null) ...[_snippet(a.snipOld!, Colors.redAccent, t), _snippet(a.snipNew ?? '', Colors.lightGreenAccent, t)],
        if ((a.kind == 'create' || a.kind == 'overwrite') && a.newText != null) _snippet(a.newText!, Colors.lightGreenAccent, t),
        if (a.kind == 'delete') Padding(padding: const EdgeInsets.only(top: 6), child: Text('Se eliminará el archivo (puedes deshacerlo).', style: TextStyle(fontSize: 12, color: t.muted))),
        if (a.detail.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: SelectableText(a.detail, style: _mono.copyWith(fontSize: 12))),
        const SizedBox(height: 10),
        if (decided)
          Text(a.decision == true ? '✓ Aprobado' : '✗ Rechazado', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: a.decision == true ? Colors.lightGreenAccent : Colors.redAccent))
        else
          Wrap(spacing: 8, runSpacing: 6, children: [
            FilledButton(onPressed: () => chat.resolve(a, true), child: const Text('Aceptar')),
            OutlinedButton(onPressed: () => chat.resolve(a, false), child: const Text('Rechazar')),
            if (a.path != null && a.newText != null) TextButton(onPressed: () => showDiffDialog(context, s, title: a.title, path: a.path!, original: a.oldText ?? '', modified: a.newText!), child: const Text('Ver diff')),
          ]),
      ]),
    );
  }

  // ───────── markdown sencillo ─────────
  List<Widget> _md(String text, IdeTheme t) {
    final out = <Widget>[];
    final re = RegExp(r'```([\w+-]*)[ \t]*\n([\s\S]*?)(?:```|$)');
    var last = 0;
    for (final m in re.allMatches(text)) {
      if (m.start > last) out.addAll(_paras(text.substring(last, m.start), t));
      out.add(_code(m.group(2) ?? '', m.group(1) ?? '', t));
      last = m.end;
    }
    if (last < text.length) out.addAll(_paras(text.substring(last), t));
    return out;
  }

  TextSpan _inline(String line, TextStyle base, IdeTheme t) {
    final spans = <InlineSpan>[];
    final re = RegExp(r'\*\*(.+?)\*\*|`([^`]+)`');
    var last = 0;
    for (final m in re.allMatches(line)) {
      if (m.start > last) spans.add(TextSpan(text: line.substring(last, m.start)));
      if (m.group(1) != null) {
        spans.add(TextSpan(text: m.group(1), style: const TextStyle(fontWeight: FontWeight.w700)));
      } else {
        spans.add(TextSpan(text: m.group(2), style: TextStyle(fontFamily: 'Consolas', fontFamilyFallback: const ['monospace'], backgroundColor: t.tab, fontSize: (base.fontSize ?? 13.5) - 0.5)));
      }
      last = m.end;
    }
    if (last < line.length) spans.add(TextSpan(text: line.substring(last)));
    return TextSpan(style: base, children: spans);
  }

  List<Widget> _paras(String text, IdeTheme t) {
    final out = <Widget>[];
    for (final raw in text.split('\n')) {
      final line = raw.trimRight();
      if (line.trim().isEmpty) continue;
      TextStyle st = const TextStyle(fontSize: 13.5, height: 1.45);
      var shown = line;
      var indent = 0.0;
      final h = RegExp(r'^(#{1,4})\s+(.*)$').firstMatch(line);
      if (h != null) {
        shown = h.group(2)!;
        st = TextStyle(fontSize: h.group(1)!.length <= 2 ? 15.5 : 14, fontWeight: FontWeight.w800, height: 1.5);
      } else if (RegExp(r'^\s*[-*]\s+').hasMatch(line)) {
        shown = '•  ${line.replaceFirst(RegExp(r'^\s*[-*]\s+'), '')}';
        indent = 6;
      }
      out.add(Padding(padding: EdgeInsets.only(bottom: 4, left: indent), child: SelectableText.rich(_inline(shown, st, t))));
    }
    return out;
  }

  Widget _code(String code, String lang, IdeTheme t) {
    final body = code.endsWith('\n') ? code.substring(0, code.length - 1) : code;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(color: t.bg, borderRadius: BorderRadius.circular(8), border: Border.all(color: t.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          padding: const EdgeInsets.only(left: 10),
          decoration: BoxDecoration(color: t.tab, borderRadius: const BorderRadius.vertical(top: Radius.circular(8))),
          child: Row(children: [
            Expanded(child: Text(lang.isEmpty ? 'código' : lang, style: TextStyle(fontSize: 11, color: t.muted))),
            iconBtn(Icons.copy, 'Copiar', () {
              Clipboard.setData(ClipboardData(text: body));
              s.info('Código copiado');
            }, size: 14),
          ]),
        ),
        Padding(padding: const EdgeInsets.all(10), child: SelectableText(body, style: _mono)),
      ]),
    );
  }

  // ───────── entrada ─────────
  Widget _inputBar(IdeTheme t) => Container(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
        decoration: BoxDecoration(border: Border(top: BorderSide(color: t.border))),
        child: Column(children: [
          if (chat.error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SelectableText(chat.error, style: const TextStyle(fontSize: 12, color: Colors.amber)),
                if (!chat.busy)
                  Wrap(spacing: 4, children: [
                    TextButton.icon(onPressed: chat.retryLast, icon: const Icon(Icons.refresh, size: 15), label: const Text('Reintentar')),
                    TextButton.icon(onPressed: chat.testConnection, icon: const Icon(Icons.network_check, size: 15), label: const Text('Probar conexión')),
                    TextButton(onPressed: chat.clearError, child: const Text('Descartar')),
                  ]),
              ]),
            ),
          Row(children: [
            FilterChip(
              avatar: const Icon(Icons.attach_file, size: 14),
              label: Text(s.current == null ? 'Archivo activo' : p.basename(s.current!.path), style: const TextStyle(fontSize: 11.5)),
              selected: _attach && s.current != null,
              visualDensity: VisualDensity.compact,
              onSelected: s.current == null ? null : (v) => setState(() => _attach = v),
            ),
            const Spacer(),
            if (chat.inTok + chat.cacheTok + chat.outTok > 0) Text('${chat.inTok + chat.cacheTok} ↑  ${chat.outTok} ↓ tokens', style: TextStyle(fontSize: 10.5, color: t.muted)),
          ]),
          const SizedBox(height: 6),
          Focus(
            onKeyEvent: (n, e) {
              if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.enter && !HardwareKeyboard.instance.isShiftPressed) {
                _send();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: TextField(
              controller: _in,
              focusNode: _focus,
              minLines: 1,
              maxLines: 6,
              style: const TextStyle(fontSize: 13.5),
              decoration: InputDecoration(
                hintText: s.root == null ? 'Describe el proyecto que quieres crear…' : 'Pídele algo sobre tu proyecto…',
                suffixIcon: chat.busy
                    ? iconBtn(Icons.stop_circle_outlined, 'Detener', chat.cancel, color: Colors.redAccent, size: 22)
                    : iconBtn(Icons.send_rounded, 'Enviar (Enter)', _send, color: t.accent, size: 20),
              ),
            ),
          ),
        ]),
      );
}
