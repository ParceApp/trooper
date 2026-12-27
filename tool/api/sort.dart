import 'dart:convert';
import 'dart:io';

/// Sorts the declarations in an extracted API file.
///
/// The extractor lists them in the order in which the file system returns the
/// entry points, which differs between machines. Parameters keep their order,
/// because it is part of the API.
void main(List<String> arguments) {
  final file = File(arguments.single);
  final api = _sorted(jsonDecode(file.readAsStringSync()));
  const encoder = JsonEncoder.withIndent('    ');
  file.writeAsStringSync(encoder.convert(api));
}

Object? _sorted(Object? value, {String? name}) {
  switch (value) {
    case Map<String, Object?>():
      return value.map(
        (key, child) => MapEntry(key, _sorted(child, name: key)),
      );
    case List<Object?>():
      final items = [for (final child in value) _sorted(child)];
      return _isUnordered(name) ? (items..sort(_compare)) : items;
    default:
      return value;
  }
}

bool _isUnordered(String? name) =>
    name != null && (name.endsWith('Declarations') || name == 'entryPoints');

int _compare(Object? a, Object? b) => _sortKey(a).compareTo(_sortKey(b));

String _sortKey(Object? item) => switch (item) {
  {'name': final String name} => '$name ${jsonEncode(item)}',
  _ => jsonEncode(item),
};
