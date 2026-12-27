import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';

/// Expects that the analyzer and the compiler report exactly the errors that
/// [source] marks.
///
/// A line that must not compile ends with `// error: <text>`. Both tools have
/// to report an error on that line, and one of the analyzer's messages must
/// contain `<text>`, so a test also pins what the developer reads.
Future<void> expectStaticErrors(String source) async {
  final expected = <int, String>{};
  for (final (index, line) in const LineSplitter().convert(source).indexed) {
    final marker = line.indexOf('// error: ');
    if (marker >= 0) {
      expected[index + 1] = line.substring(marker + '// error: '.length).trim();
    }
  }

  final directory = Directory.systemTemp.createTempSync('trooper_static_');
  try {
    final packageConfig = await Isolate.packageConfig;
    final target = File('${directory.path}/.dart_tool/package_config.json')
      ..createSync(recursive: true);
    target.writeAsStringSync(_absoluteConfig(packageConfig!));
    final file = File('${directory.path}/main.dart')..writeAsStringSync(source);

    final analyzer = _analyze(file.path);
    final compiler = _compile(file.path);
    final analyzerErrors = await analyzer;
    final compilerErrors = await compiler;

    expect(
      analyzerErrors.keys.toSet(),
      expected.keys.toSet(),
      reason: 'lines with analyzer errors: $analyzerErrors',
    );
    expect(
      compilerErrors,
      expected.keys.toSet(),
      reason: 'lines with compiler errors',
    );
    for (final MapEntry(key: line, value: text) in expected.entries) {
      expect(
        analyzerErrors[line],
        anyElement(contains(text)),
        reason: 'line $line',
      );
    }
  } finally {
    directory.deleteSync(recursive: true);
  }
}

String _absoluteConfig(Uri packageConfig) {
  final json =
      jsonDecode(File.fromUri(packageConfig).readAsStringSync())
          as Map<String, dynamic>;
  for (final package in json['packages'] as List<dynamic>) {
    final entry = package as Map<String, dynamic>;
    entry['rootUri'] = packageConfig
        .resolve(entry['rootUri'] as String)
        .toString();
  }
  return jsonEncode(json);
}

/// The error messages of `dart analyze` per line.
Future<Map<int, List<String>>> _analyze(String path) async {
  final result = await Process.run(Platform.resolvedExecutable, [
    'analyze',
    '--format=machine',
    path,
  ]);
  final errors = <int, List<String>>{};
  for (final line in const LineSplitter().convert('${result.stdout}')) {
    // SEVERITY|TYPE|CODE|FILE|LINE|COLUMN|LENGTH|MESSAGE
    final fields = line.split('|');
    if (fields.length < 8 || fields.first != 'ERROR') continue;
    errors
        .putIfAbsent(int.parse(fields[4]), () => [])
        .add(fields.skip(7).join('|'));
  }
  return errors;
}

/// The lines on which the compiler reports an error.
Future<Set<int>> _compile(String path) async {
  final result = await Process.run(Platform.resolvedExecutable, [
    'compile',
    'kernel',
    path,
    '--output=$path.dill',
  ]);
  final error = RegExp(r'main\.dart:(\d+):\d+: Error: ');
  return {
    for (final match in error.allMatches('${result.stdout}${result.stderr}'))
      int.parse(match[1]!),
  };
}
