import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../state/ide_state.dart';

/// Prueba de 10 s: mide si los clics y las teclas llegan al editor y cuánto tarda el puente con el WebView.
Future<void> showEditorDiagnostics(BuildContext c, IdeState s) async {
  final go = await showDialog<bool>(
    context: c,
    builder: (ctx) => AlertDialog(
      backgroundColor: s.theme.panel,
      surfaceTintColor: Colors.transparent,
      title: const Text('Diagnóstico del editor', style: TextStyle(fontSize: 17)),
      content: const SizedBox(
        width: 460,
        child: Text(
          'Al pulsar «Iniciar», este cuadro se cierra y tendrás 10 segundos para usar el editor con normalidad: '
          'haz clic, escribe, borra, copia y pega. Después verás un informe que indica si el editor recibió tus acciones '
          'y si la aplicación está lenta.',
          style: TextStyle(height: 1.45),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Iniciar prueba de 10 s')),
      ],
    ),
  );
  if (go != true || !c.mounted) return;
  await s.onDiagnose?.call(true);
  s.info('Prueba en curso: usa el editor durante 10 segundos…');
  await Future.delayed(const Duration(seconds: 10));
  final text = await (s.onDiagnose?.call(false) ?? Future.value('El editor no está disponible.'));
  if (!c.mounted) return;
  await showDialog<void>(
    context: c,
    builder: (ctx) => AlertDialog(
      backgroundColor: s.theme.panel,
      surfaceTintColor: Colors.transparent,
      title: const Text('Resultado del diagnóstico', style: TextStyle(fontSize: 17)),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(child: SelectableText(text, style: const TextStyle(fontSize: 13, height: 1.5, fontFamily: 'Consolas', fontFamilyFallback: ['monospace']))),
      ),
      actions: [
        TextButton(onPressed: () { Clipboard.setData(ClipboardData(text: text)); s.info('Resultado copiado'); }, child: const Text('Copiar')),
        TextButton(onPressed: () { Navigator.pop(ctx); s.restartEditor(); }, child: const Text('Reiniciar el editor')),
        FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cerrar')),
      ],
    ),
  );
}
