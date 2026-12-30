// delegate_app - split a task, send parts to AI slots, join the results.
// Reassembly intent: every worker returns the same compact pack, so the joiner can merge them.
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'codec.dart';

class Slot {
  String name, url, model, key;
  bool on;
  Slot({required this.name, required this.url, required this.model, required this.key, this.on = true});
  Map<String, dynamic> toJson() => {'name': name, 'url': url, 'model': model, 'key': key, 'on': on};
  factory Slot.fromJson(Map<String, dynamic> j) => Slot(
      name: j['name'] ?? '', url: j['url'] ?? '', model: j['model'] ?? '', key: j['key'] ?? '',
      on: j['on'] ?? true);
}

// One chat call to one slot. Endpoints must accept the OpenAI-style chat body.
Future<String> askSlot(Slot s, String system, String user, {bool asJson = true}) async {
  final res = await http.post(Uri.parse(s.url),
      headers: {'Authorization': 'Bearer ${s.key}', 'Content-Type': 'application/json'},
      body: jsonEncode({
        'model': s.model,
        'temperature': 0.2,
        'messages': [
          {'role': 'system', 'content': system},
          {'role': 'user', 'content': user},
        ],
        if (asJson) 'response_format': {'type': 'json_object'},
      }));
  if (res.statusCode != 200) throw Exception('${s.name}: ${res.statusCode} ${res.body}');
  return jsonDecode(utf8.decode(res.bodyBytes))['choices'][0]['message']['content'] as String;
}

Map<String, dynamic> cleanJson(String text) {
  var t = text.trim();
  if (t.startsWith('```')) t = t.split('\n').skip(1).join('\n').split('```').first;
  return jsonDecode(t.substring(t.indexOf('{'), t.lastIndexOf('}') + 1)) as Map<String, dynamic>;
}

Map<String, dynamic> defaultProtocol() => {
      'version': 1,
      'bestScore': 0.0,
      'structure':
          'Each message uses ROLE, GOAL, INPUT, OUTPUT, BOUNDS. No long prose. Stay inside your part.',
      'format':
          'P<id>|<D|P|B>|summary|point~detail~h/m/l;...|risks|questions, then @@A name blocks for code.',
      'shape': 'part_id, status, summary, findings, artifacts, risks, open_questions',
      'change_note': 'initial',
    };

Future<List<Map<String, dynamic>>> plan(
    String task, Slot planner, List<Slot> pool, Map<String, dynamic> proto) async {
  final names = pool.map((s) => s.name).join(', ');
  final system =
      'You split a task into independent parts for other AI workers.\n'
      'Structure: ${proto['structure']}\n'
      'Each part is done alone. Give each part a clear goal, the exact inputs, and the worker that fits best.\n'
      'A final AI joins the parts, so cover the whole task with no overlap and add reassemble_note.\n'
      'Pick worker from: $names.\n'
      'Return JSON only: {"parts":[{"id":"1","title":"...","worker":"...","goal":"...","inputs":"...","reassemble_note":"..."}]}';
  final data = cleanJson(await askSlot(planner, system, 'TASK:\n$task'));
  return (data['parts'] as List).cast<Map<String, dynamic>>();
}

Future<Map<String, dynamic>> delegate(
    Map<String, dynamic> part, String task, Slot slot, Map<String, dynamic> proto) async {
  // Reassembly intent: the worker knows its part goes into a joint answer,
  // so it returns the compact pack, not long text.
  final system =
      'You are one worker in a team that builds one final answer.\n'
      'Structure: ${proto['structure']}\n'
      'A joiner AI merges your output with other workers and does not see the task.\n'
      'Return ONLY the compact pack format, no JSON, no extra text.\n'
      'Format: ${proto['format']}\n'
      'Fields: ${proto['shape']}\n'
      'Rules: stay inside your part. Short facts. Put code or commands in @@A blocks. '
      'Put unclear items in the questions field.';
  final user = 'FULL TASK (context only):\n$task\n\nYOUR PART:\nid: ${part['id']}\n'
      'Title: ${part['title']}\nGoal: ${part['goal']}\nInputs: ${part['inputs']}\n'
      'Fits the answer: ${part['reassemble_note'] ?? ''}';
  try {
    var p = unpack(await askSlot(slot, system, user, asJson: false));
    p['part_id'] = part['id'];
    return p;
  } catch (e) {
    return {
      'part_id': part['id'], 'status': 'blocked', 'summary': 'Worker failed: $e',
      'findings': <dynamic>[], 'artifacts': <dynamic>[], 'risks': ['$e'], 'open_questions': <dynamic>[],
    };
  }
}

Future<String> reassemble(
    String task, List parts, List results, Slot joiner, Map<String, dynamic> proto) async {
  final system =
      'You join part results into one final answer for the task.\n'
      'Each result has: status, summary, findings with confidence, artifacts, risks, open questions.\n'
      'Steps: order results for the task; merge findings and remove copies; keep artifacts with names; '
      'list conflicts and parts with status != done; list open questions last. '
      'Do not invent facts that no part gave.\n'
      'Communication rules: ${proto['structure']}\n'
      'Return text with sections: ANSWER, ARTIFACTS, RISKS, GAPS AND CONFLICTS, OPEN QUESTIONS.';
  return askSlot(joiner, system, jsonEncode({'task': task, 'parts': parts, 'results': results}),
      asJson: false);
}

// Improver: reads the current protocol and run notes, returns a new version.
// It changes instructions only. It never changes app code.
Future<Map<String, dynamic>> improve(
    Map<String, dynamic> proto, String notes, Slot slot) async {
  final system =
      'You improve a communication protocol between AI workers.\n'
      'Keep it short. Every field must help clarity or reduce tokens.\n'
      'Never remove part_id, status, summary, or the rule: stay inside your part.\n'
      'Return JSON only: {"structure":"...","format":"...","shape":"...","change_note":"one sentence"}';
  final res = cleanJson(await askSlot(slot, system,
      'CURRENT PROTOCOL:\n${jsonEncode(proto)}\n\nRUN NOTES:\n$notes'));
  return {
    'version': (proto['version'] as int) + 1,
    'bestScore': proto['bestScore'],
    'structure': res['structure'] ?? proto['structure'],
    'format': res['format'] ?? proto['format'],
    'shape': res['shape'] ?? proto['shape'],
    'change_note': res['change_note'] ?? '',
  };
}

Future<void> saveSlots(List<Slot> s) async =>
    (await SharedPreferences.getInstance()).setString('slots', jsonEncode(s.map((x) => x.toJson()).toList()));

void main() => runApp(const MaterialApp(home: DelegateScreen()));

class DelegateScreen extends StatefulWidget {
  const DelegateScreen({super.key});
  @override
  State<DelegateScreen> createState() => _DelegateScreenState();
}

class _DelegateScreenState extends State<DelegateScreen> {
  final taskCtrl = TextEditingController();
  List<Slot> slots = [];
  Map<String, dynamic> proto = defaultProtocol();
  String log = '';
  String output = '';
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    final rawSlots = jsonDecode(p.getString('slots') ?? '[]') as List;
    final rawProto = p.getString('protocol');
    setState(() {
      slots = rawSlots.map((j) => Slot.fromJson((j as Map).cast<String, dynamic>())).toList();
      if (rawProto != null) proto = (jsonDecode(rawProto) as Map).cast<String, dynamic>();
    });
  }

  Future<void> openSettings() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => SettingsPage(slots: slots)));
    await _load();
  }

  Future<void> run() async {
    final task = taskCtrl.text.trim();
    if (task.isEmpty) return;
    setState(() { busy = true; log = ''; output = ''; });
    try {
      final on = slots.where((s) => s.on && s.key.isNotEmpty && s.url.isNotEmpty && s.model.isNotEmpty).toList();
      if (on.isEmpty) throw Exception('Add an AI slot with URL, model and key in Settings.');
      Slot pick(Map<String, dynamic> part, int i) {
        final named = on.where((s) => s.name == part['worker']);
        return named.isNotEmpty ? named.first : on[i % on.length];
      }
      final planner = on.first;
      final parts = await plan(task, planner, on, proto);
      final results = <Map<String, dynamic>>[];
      var done = 0;
      for (var i = 0; i < parts.length; i++) {
        final p = parts[i];
        final slot = pick(p, i);
        setState(() => log += 'Part ${p['id']}: ${p['title']} -> ${slot.name}\n');
        final r = await delegate(p, task, slot, proto);
        if (r['status'] == 'done') done++;
        results.add(r);
      }
      final joiner = on.length > 1 ? on[1] : planner;
      final answer = await reassemble(task, parts, results, joiner, proto);
      setState(() => output = answer);
      await _evolve(parts, results, done, answer, on);
    } catch (e) {
      setState(() => output = 'Error: $e');
    } finally {
      setState(() => busy = false);
    }
  }

  Future<void> _evolve(List parts, List<Map<String, dynamic>> results, int done, String answer, List<Slot> on) async {
    final gaps = RegExp(r'GAPS AND CONFLICTS([\s\S]*)').firstMatch(answer)?.group(1)?.trim() ?? '';
    final conflicts = RegExp(r'conflict', caseSensitive: false).allMatches(gaps).length;
    final score = parts.isEmpty ? 0.0 : (done / parts.length) - 0.05 * conflicts;
    final notes = 'parts: ${parts.length}\ndone: $done\nconflicts: $conflicts\n'
        'gaps and conflicts:\n$gaps\ncompact results:\n${results.map(pack).join('\n')}';
    try {
      final next = await improve(proto, notes, on.first);
      if (score >= ((proto['bestScore'] as num?) ?? 0)) {
        next['bestScore'] = score;
        setState(() { proto = next; log += 'Protocol v${next['version']} saved: ${next['change_note']}\n'; });
        await (await SharedPreferences.getInstance()).setString('protocol', jsonEncode(proto));
      } else {
        setState(() => log += 'Protocol v${next['version']} not saved (score $score)\n');
      }
    } catch (e) {
      setState(() => log += 'Protocol update skipped: $e\n');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text('Free AI Delegate  ·  protocol v${proto['version']}'),
          actions: [
            IconButton(onPressed: busy ? null : openSettings, icon: const Icon(Icons.settings), tooltip: 'AI slots'),
          ],
        ),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          TextField(controller: taskCtrl, maxLines: 4,
              decoration: const InputDecoration(labelText: 'Task', border: OutlineInputBorder())),
          const SizedBox(height: 8),
          Text('Ready slots: ${slots.where((s) => s.on && s.key.isNotEmpty).length}',
              style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 8),
          FilledButton(onPressed: busy ? null : run, child: Text(busy ? 'Working...' : 'Run')),
          if (log.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(log)),
          if (output.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: SelectableText(output)),
        ]),
      );
}

class SettingsPage extends StatefulWidget {
  final List<Slot> slots;
  const SettingsPage({super.key, required this.slots});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late List<Slot> slots = List.of(widget.slots);

  Future<void> _edit([Slot? old]) async {
    final c = [
      for (final v in [old?.name ?? '', old?.url ?? '', old?.model ?? '', old?.key ?? ''])
        TextEditingController(text: v)
    ];
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(old == null ? 'Add AI slot' : 'Edit AI slot'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: c[0], decoration: const InputDecoration(labelText: 'Name')),
            TextField(controller: c[1], maxLines: null,
                decoration: const InputDecoration(labelText: 'Chat URL (OpenAI-style)')),
            TextField(controller: c[2], decoration: const InputDecoration(labelText: 'Model')),
            TextField(controller: c[3], obscureText: true, decoration: const InputDecoration(labelText: 'API key')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    final s = Slot(name: c[0].text.trim(), url: c[1].text.trim(), model: c[2].text.trim(),
        key: c[3].text.trim(), on: old?.on ?? true);
    if (old == null) {
      setState(() => slots.add(s));
    } else {
      final i = slots.indexOf(old);
      setState(() => slots[i] = s);
    }
    await saveSlots(slots);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('AI slots')),
        body: ListView(children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('One slot = one AI service with an OpenAI-style chat URL, a model and a key. '
                'Keys are saved on the phone. Slots marked on are used in runs.'),
          ),
          for (final s in slots)
            ListTile(
              title: Text(s.name),
              subtitle: Text('${s.model}\n${s.url}'),
              isThreeLine: true,
              leading: Switch(
                value: s.on,
                onChanged: (v) async {
                  setState(() => s.on = v);
                  await saveSlots(slots);
                },
              ),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(icon: const Icon(Icons.edit), onPressed: () => _edit(s)),
                IconButton(
                  icon: const Icon(Icons.delete),
                  onPressed: () async {
                    setState(() => slots.remove(s));
                    await saveSlots(slots);
                  },
                ),
              ]),
            ),
        ]),
        floatingActionButton: FloatingActionButton(onPressed: () => _edit(), child: const Icon(Icons.add)),
      );
}

// Example slot values to type in Settings (check current free models and limits):
//   Gemini:      name "Gemini",      URL https://generativelanguage.googleapis.com/v1beta/openai/chat/completions
//   Groq:        name "Groq",        URL https://api.groq.com/openai/v1/chat/completions
//   Grok (xAI):  name "Grok",        URL https://api.x.ai/v1/chat/completions
//   Claude:      name "Claude",      URL https://api.anthropic.com/v1/chat/completions
//   OpenRouter:  name "OpenRouter",  URL https://openrouter.ai/api/v1/chat/completions
