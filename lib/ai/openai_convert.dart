import 'dart:convert';

/// Herramientas en formato OpenAI (function calling) a partir de las definiciones de Anthropic.
List<Map<String, dynamic>> openAiTools(List<Map<String, dynamic>> tools) => [
      for (final t in tools)
        {
          'type': 'function',
          'function': {'name': t['name'], 'description': t['description'], 'parameters': t['input_schema']},
        },
    ];

/// Convierte la conversación (formato interno = bloques de Anthropic) al formato de OpenAI.
/// Así se puede cambiar de proveedor en mitad de un chat.
List<Map<String, dynamic>> toOpenAiMessages(String system, List<Map<String, dynamic>> api, Map<String, dynamic> extras) {
  final out = <Map<String, dynamic>>[
    {'role': 'system', 'content': system},
  ];
  for (final m in api) {
    final role = m['role'];
    final c = m['content'];
    if (role == 'user') {
      if (c is String) {
        out.add({'role': 'user', 'content': c});
      } else if (c is List) {
        final texts = <String>[];
        for (final b in c) {
          if (b is! Map) continue;
          if (b['type'] == 'tool_result') {
            out.add({'role': 'tool', 'tool_call_id': b['tool_use_id'], 'content': '${b['content']}'});
          } else if (b['type'] == 'text') {
            texts.add('${b['text']}');
          }
        }
        if (texts.isNotEmpty) out.add({'role': 'user', 'content': texts.join('\n')});
      }
    } else if (role == 'assistant') {
      final text = StringBuffer();
      final calls = <Map<String, dynamic>>[];
      if (c is String) {
        text.write(c);
      } else if (c is List) {
        for (final b in c) {
          if (b is! Map) continue;
          if (b['type'] == 'text') {
            text.write(b['text']);
          } else if (b['type'] == 'tool_use') {
            final id = '${b['id']}';
            calls.add({
              'id': id,
              'type': 'function',
              'function': {'name': b['name'], 'arguments': jsonEncode(b['input'] ?? {})},
              if (extras[id] != null) 'extra_content': extras[id],
            });
          }
        }
      }
      final msg = <String, dynamic>{'role': 'assistant', 'content': text.isEmpty ? null : text.toString()};
      if (calls.isNotEmpty) msg['tool_calls'] = calls;
      out.add(msg);
    }
  }
  return out;
}
