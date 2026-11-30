import 'dart:convert';
import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';

/// Guarda las API keys (una por proveedor).
/// Windows: cifradas con DPAPI (solo tu usuario de Windows puede descifrarlas).
/// Otros sistemas: en las preferencias de la app, sin cifrar.
class SecretStore {
  static bool get encrypted => Platform.isWindows;

  // 'anthropic' conserva los nombres antiguos para no perder la clave ya guardada.
  static String _enc(String id) => id == 'anthropic' ? 'ai.key.enc' : 'ai.key.enc.$id';
  static String _plain(String id) => id == 'anthropic' ? 'ai.key.plain' : 'ai.key.plain.$id';

  static Future<String?> load([String id = 'anthropic']) async {
    final sp = await SharedPreferences.getInstance();
    if (Platform.isWindows) {
      final enc = sp.getString(_enc(id));
      if (enc == null || enc.isEmpty) return null;
      return _ps(r'$b = [Console]::In.ReadToEnd().Trim(); $s = ConvertTo-SecureString $b; $p = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s); [Runtime.InteropServices.Marshal]::PtrToStringBSTR($p)', enc);
    }
    return sp.getString(_plain(id));
  }

  static Future<bool> save(String id, String key) async {
    final sp = await SharedPreferences.getInstance();
    if (Platform.isWindows) {
      final enc = await _ps(r'$k = [Console]::In.ReadToEnd().Trim(); $s = ConvertTo-SecureString $k -AsPlainText -Force; ConvertFrom-SecureString $s', key);
      if (enc == null || enc.isEmpty) return false;
      await sp.setString(_enc(id), enc);
      return true;
    }
    await sp.setString(_plain(id), key);
    return true;
  }

  static Future<void> clear([String id = 'anthropic']) async {
    final sp = await SharedPreferences.getInstance();
    await sp.remove(_enc(id));
    await sp.remove(_plain(id));
  }

  /// Ejecuta PowerShell pasando el dato por stdin (nunca por la línea de comandos).
  static Future<String?> _ps(String script, String stdinText) async {
    try {
      final p = await Process.start('powershell', ['-NoProfile', '-NonInteractive', '-Command', script]);
      p.stdin.write(stdinText);
      await p.stdin.close();
      final out = await utf8.decodeStream(p.stdout);
      await p.stderr.drain<void>();
      final code = await p.exitCode;
      return code == 0 ? out.trim() : null;
    } catch (_) {
      return null;
    }
  }
}
