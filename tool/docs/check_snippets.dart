// Fails when a code block in the documentation differs from the source it was
// copied from, so the guides only show code that is analyzed and tested.
//
// A block is checked when the line before its fence is
//   <!-- snippet: path/from/repo/root.dart#region -->
// and the source marks the region with `// #region name` and `// #endregion`.
//
// Run from the repository root:
//   dart run tool/docs/check_snippets.dart         check
//   dart run tool/docs/check_snippets.dart --fix   copy the sources into docs
import 'dart:io';

final _marker = RegExp(r'^<!-- snippet: (\S+)#(\S+) -->$');
final _regionStart = RegExp(r'^\s*// #region (\S+)$');
final _regionEnd = RegExp(r'^\s*// #endregion');

void main(List<String> args) {
  final fix = args.contains('--fix');
  final docs = <File>[
    File('README.md'),
    ...Directory('docs/guide').listSync().whereType<File>(),
    for (final package in Directory('packages').listSync()) ...[
      File('${package.path}/README.md'),
      ..._skills(Directory('${package.path}/skills')),
    ],
  ].where((file) => file.path.endsWith('.md') && file.existsSync());

  var checked = 0;
  final stale = <String>[];
  for (final doc in docs) {
    final lines = doc.readAsLinesSync();
    final output = <String>[];
    for (var i = 0; i < lines.length; i++) {
      output.add(lines[i]);
      final match = _marker.firstMatch(lines[i]);
      if (match == null) continue;

      final end = lines.indexOf('```', i + 2);
      if (!lines[i + 1].startsWith('```') || end == -1) {
        _fail('${doc.path}:${i + 1}: no code block after the snippet marker.');
      }
      final expected = _region(match[1]!, match[2]!);
      final actual = lines.sublist(i + 2, end);
      checked++;
      if (actual.join('\n') != expected.join('\n')) {
        stale.add('${doc.path}:${i + 1}: ${match[1]}#${match[2]}');
      }
      output
        ..add(lines[i + 1])
        ..addAll(expected)
        ..add('```');
      i = end;
    }
    if (fix) doc.writeAsStringSync('${output.join('\n')}\n');
  }

  if (stale.isNotEmpty && !fix) {
    _fail(
      'Outdated snippets:\n${stale.join('\n')}\n'
      'Run: dart run tool/docs/check_snippets.dart --fix',
    );
  }
  stdout.writeln('$checked snippets ${fix ? 'updated' : 'up to date'}.');
}

/// The SKILL.md files of the agent skills a package ships.
Iterable<File> _skills(Directory directory) => directory.existsSync()
    ? directory
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('SKILL.md'))
    : const [];

/// The lines of region [name] in [path], without nested region markers and
/// without the common indentation.
List<String> _region(String path, String name) {
  final lines = File(path).readAsLinesSync();
  final start = lines.indexWhere((l) => _regionStart.firstMatch(l)?[1] == name);
  if (start == -1) _fail('$path has no region "$name".');

  final body = <String>[];
  var depth = 0;
  for (final line in lines.skip(start + 1)) {
    if (_regionStart.hasMatch(line)) {
      depth++;
    } else if (_regionEnd.hasMatch(line)) {
      if (depth == 0) break;
      depth--;
    } else {
      body.add(line);
    }
  }
  while (body.isNotEmpty && body.last.trim().isEmpty) {
    body.removeLast();
  }

  final indent = body
      .where((l) => l.trim().isNotEmpty)
      .map((l) => l.length - l.trimLeft().length)
      .fold<int?>(null, (min, n) => min == null || n < min ? n : min);
  return [
    for (final line in body)
      line.trim().isEmpty ? '' : line.substring(indent ?? 0),
  ];
}

Never _fail(String message) {
  stderr.writeln(message);
  exit(1);
}
