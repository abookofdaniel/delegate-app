// Compact pack format. The model reads and writes this text directly.
// Header: P<id>|<status>|<summary>|<findings>|<risks>|<questions>
// Lists use ';'. Tuples use '~'. No '|' inside text.
// Artifacts follow as blocks:  @@A <name>\n<content>\n@@
String pack(Map<String, dynamic> r) {
  String c(Object? v) => '$v'.replaceAll('\n', ' ').replaceAll('|', '/').trim();
  final f = (r['findings'] as List? ?? []).map((x) {
    final m = x as Map;
    final k = {'high': 'h', 'medium': 'm', 'low': 'l'}[m['confidence']] ?? 'm';
    return '${c(m['point'])}~${c(m['detail'])}~$k';
  }).join(';');
  final s = {'done': 'D', 'partial': 'P', 'blocked': 'B'}[r['status']] ?? 'P';
  final b = StringBuffer('P${r['part_id']}|$s|${c(r['summary'])}|$f|'
      '${(r['risks'] as List? ?? []).map(c).join(';')}|'
      '${(r['open_questions'] as List? ?? []).map(c).join(';')}\n');
  for (final a in (r['artifacts'] as List? ?? [])) {
    b.writeln('@@A ${a['name']}');
    b.writeln(a['content']);
    b.writeln('@@');
  }
  return b.toString();
}

Map<String, dynamic> unpack(String text) {
  final lines = text.replaceAll('\r', '').split('\n');
  final h = lines.first.split('|');
  List<List<String>> tup(String s) =>
      s.isEmpty ? [] : s.split(';').map((x) => x.split('~')).toList();
  final o = <String, dynamic>{
    'part_id': h[0].replaceFirst('P', ''),
    'status': {'D': 'done', 'P': 'partial', 'B': 'blocked'}[h[1]] ?? 'partial',
    'summary': h.length > 2 ? h[2] : '',
    'findings': tup(h.length > 3 ? h[3] : '').map((t) => {
          'point': t[0],
          'detail': t.length > 1 ? t[1] : '',
          'confidence':
              {'h': 'high', 'm': 'medium', 'l': 'low'}[t.length > 2 ? t[2] : 'm'] ?? 'medium',
        }).toList(),
    'risks': h.length > 4 && h[4].isNotEmpty ? h[4].split(';') : [],
    'open_questions': h.length > 5 && h[5].isNotEmpty ? h[5].split(';') : [],
    'artifacts': <Map<String, String>>[],
  };
  String? name;
  final body = <String>[];
  for (final l in lines.skip(1)) {
    if (l.startsWith('@@A ')) {
      name = l.substring(4);
      body.clear();
    } else if (l == '@@' && name != null) {
      (o['artifacts'] as List).add({'name': name, 'content': body.join('\n')});
      name = null;
    } else if (name != null) {
      body.add(l);
    }
  }
  return o;
}
