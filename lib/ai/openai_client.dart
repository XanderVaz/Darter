import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'claude_client.dart';

String _trimSlash(String s) => s.endsWith('/') ? s.substring(0, s.length - 1) : s;

/// Cliente de la API compatible con OpenAI (/chat/completions) con respuesta en streaming (SSE).
/// Sirve para Gemini, Qwen, DeepSeek, OpenAI, Mistral, Groq, xAI, OpenRouter, Ollama, LM Studio…
class OpenAiClient {
  OpenAiClient(this.baseUrl, this.apiKey, {this.headers = const {}});
  final String baseUrl, apiKey;
  final Map<String, String> headers;
  http.Client? _client;

  void cancel() {
    _client?.close();
    _client = null;
  }

  Stream<Map<String, dynamic>> stream(Map<String, dynamic> body) async* {
    final client = http.Client();
    _client = client;
    try {
      final req = http.Request('POST', Uri.parse('${_trimSlash(baseUrl)}/chat/completions'))
        ..headers.addAll({'content-type': 'application/json', if (apiKey.isNotEmpty) 'authorization': 'Bearer $apiKey', ...headers})
        ..body = jsonEncode({...body, 'stream': true});
      final res = await client.send(req).timeout(const Duration(seconds: 75), onTimeout: () => throw ApiError(504, 'El proveedor no respondió en 75 s. Revisa tu conexión a internet, la URL, la clave o el modelo.'));
      if (res.statusCode != 200) {
        throw apiErrorFrom(res.statusCode, await res.stream.bytesToString(), res.headers['retry-after']);
      }
      final lines = res.stream.transform(utf8.decoder).transform(const LineSplitter()).timeout(const Duration(seconds: 120), onTimeout: (sink) {
        sink.addError(ApiError(504, 'El proveedor dejó de enviar datos (120 s sin respuesta).'));
        sink.close();
      });
      await for (final line in lines) {
        if (!line.startsWith('data:')) continue;
        final d = line.substring(5).trim();
        if (d.isEmpty) continue;
        if (d == '[DONE]') break;
        try {
          yield jsonDecode(d) as Map<String, dynamic>;
        } catch (_) {}
      }
    } finally {
      client.close();
      if (_client == client) _client = null;
    }
  }

  /// Lista de modelos del proveedor (GET /models).
  static Future<List<String>> listModels(String baseUrl, String key, {Map<String, String> headers = const {}}) async {
    final res = await http
        .get(Uri.parse('${_trimSlash(baseUrl)}/models'), headers: {if (key.isNotEmpty) 'authorization': 'Bearer $key', ...headers})
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) throw apiErrorFrom(res.statusCode, res.body, res.headers['retry-after']);
    final j = jsonDecode(utf8.decode(res.bodyBytes));
    final list = (j is Map ? j['data'] : j) as List? ?? const [];
    return [
      for (final m in list)
        if (m is Map && m['id'] != null) '${m['id']}'.replaceFirst(RegExp(r'^models/'), ''),
    ]..sort();
  }
}
