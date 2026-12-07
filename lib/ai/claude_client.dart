import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

class ApiError implements Exception {
  ApiError(this.status, this.message, {this.retryAfter, this.fatal = false});
  final bool fatal;
  final int status;
  final String message;
  final int? retryAfter;
  bool get retryable => !fatal && (status == 429 || status == 500 || status == 502 || status == 503 || status == 529);
  @override
  String toString() => message;
}

ApiError apiErrorFrom(int status, String body, String? retryAfter) {
  var msg = body;
  try {
    final j = jsonDecode(body);
    msg = '${j['error']?['message'] ?? body}';
  } catch (_) {}
  if (msg.toLowerCase().contains('credit balance')) {
    return ApiError(status, 'Tu saldo de la API se agotó. Añade crédito en console.anthropic.com → Billing.');
  }
  if (msg.toLowerCase().contains('insufficient_quota') || msg.toLowerCase().contains('exceeded your current quota')) {
    return ApiError(status, 'Sin cuota o saldo en tu cuenta del proveedor. Revisa tu plan y tu facturación.');
  }
  final low = body.toLowerCase();
  if (status == 429 && (low.contains('perday') || low.contains('per day') || low.contains('daily'))) {
    return ApiError(status, 'Se agotó la cuota diaria de este modelo en tu plan. Elige otro modelo (por ejemplo uno «lite»), cambia de proveedor o espera a que se restablezca.', fatal: true);
  }
  var ra = int.tryParse(retryAfter ?? '');
  final rd = RegExp(r'"retryDelay"\s*:\s*"(\d+(?:\.\d+)?)s"').firstMatch(body);
  if (ra == null && rd != null) ra = double.parse(rd.group(1)!).ceil();
  final friendly = switch (status) {
    401 => 'La API key no es válida o fue revocada. Revísala en el menú ⋮ del chat.',
    403 => 'Tu API key no tiene permiso para este modelo o recurso.',
    404 => 'El modelo no existe o no está disponible para tu cuenta. Elige otro en «Modelo → Actualizar lista de modelos».',
    413 => 'La conversación es demasiado grande. Empieza un chat nuevo.',
    429 => 'Límite de uso alcanzado (demasiadas peticiones o tokens por minuto). Espera unos segundos.',
    503 || 529 => 'Los servidores de Anthropic están saturados. Reintenta en unos segundos.',
    _ => null,
  };
  return ApiError(status, friendly ?? 'Error de la API ($status): $msg', retryAfter: ra);
}

/// Cliente mínimo de la Messages API de Anthropic con respuesta en streaming (SSE).
class ClaudeClient {
  ClaudeClient(this.apiKey);
  final String apiKey;
  http.Client? _client;

  void cancel() {
    _client?.close();
    _client = null;
  }

  /// Lista de modelos de la cuenta (GET /v1/models).
  static Future<List<String>> listModels(String key) async {
    final res = await http
        .get(Uri.parse('https://api.anthropic.com/v1/models?limit=100'), headers: {'x-api-key': key, 'anthropic-version': '2023-06-01'})
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) throw apiErrorFrom(res.statusCode, res.body, res.headers['retry-after']);
    final j = jsonDecode(utf8.decode(res.bodyBytes));
    return [
      for (final m in ((j is Map ? j['data'] : null) as List? ?? const []))
        if (m is Map && m['id'] != null) '${m['id']}',
    ];
  }

  Stream<Map<String, dynamic>> stream(Map<String, dynamic> body) async* {
    final client = http.Client();
    _client = client;
    try {
      final req = http.Request('POST', Uri.parse('https://api.anthropic.com/v1/messages'))
        ..headers.addAll({'x-api-key': apiKey, 'anthropic-version': '2023-06-01', 'content-type': 'application/json'})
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
        if (d.isEmpty || d == '[DONE]') continue;
        yield jsonDecode(d) as Map<String, dynamic>;
      }
    } finally {
      client.close();
      if (_client == client) _client = null;
    }
  }
}
