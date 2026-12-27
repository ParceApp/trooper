import 'package:meta/meta.dart';
import 'package:trooper/types/parameter.dart';

/// An immutable, zero-cost identifier representing a query or resource.
///
/// Wraps a Dart 3 record `(String name, Object? key)` as an
/// extension type, leveraging built-in compile-time record value equality
/// and hash code generation.
///
/// ### Example:
/// ```dart
/// // Unkeyed query:
/// const key1 = QueryKey('user_profile', ());
///
/// // Keyed query for specific entity:
/// const key2 = QueryKey.keyed('lecture', parameter: (), key: 42);
///
/// // Native value equality:
/// assert(key2 == QueryKey.keyed('lecture', parameter: (), key: 42));
/// ```
extension type const QueryKey._(
  (String name, Parameter parameter, Object? key) _value
) {
  /// Creates an unkeyed [QueryKey] with a [name].
  const QueryKey(String name, Parameter parameter)
    : _value = (name, parameter, null);

  /// Creates a keyed [QueryKey] identifying an entity [key] within a [name] collection.
  const QueryKey.keyed(
    String name, {
    required Parameter parameter,
    required Object key,
  }) : _value = (name, parameter, key);

  /// The namespace name of the query (e.g. `'tasks'`, `'user_profile'`).
  String get name => _value.$1;

  /// The parameters associated with the query, or an empty record for queries without a parameter (e.g. the `filter` of a list).
  Parameter get parameter => _value.$2;

  /// The entity identifier within the namespace, or `null` for unkeyed single queries (e.g. the `id` of an user).
  Object? get key => _value.$3;

  /// Whether this query targets a specific entity key.
  bool get isKeyed => key != null;

  /// Whether this query has a non-empty parameter.
  bool get hasParameter => parameter != const ();

  /// Checks whether this key belongs to the specified query [name].
  bool matchesName(String name) => this.name == name;

  /// Checks whether this key matches [parameter].
  bool matchesParameter(Parameter parameter) => this.parameter == parameter;

  /// Checks whether this key belongs to the specified entity [entityKey].
  bool matchesKey(Object? entityKey) => key == entityKey;

  /// Checks whether this key matches the specified [name], [parameter], and [entityKey].
  bool matches({
    required String name,
    required Parameter parameter,
    required Object? entityKey,
  }) =>
      matchesName(name) && matchesParameter(parameter) && matchesKey(entityKey);

  /// Checks whether this key matches the specified [name] and [entityKey].
  bool matchesNameAndKey({required String name, required Object? entityKey}) =>
      matchesName(name) && matchesKey(entityKey);

  /// Generates a deterministic identifier that is a combination of name and key, suitable for queueing, logging and diagnostics.
  String get identifier {
    final buffer = StringBuffer(name);
    if (isKeyed) buffer.write(':$key');
    return buffer.toString();
  }

  /// Version of the [storageKey] layout. Keys written by an older layout are
  /// never read again.
  static const int storageKeyVersion = 1;

  /// Prefix shared by every [storageKey], whatever its layout version.
  @internal
  static const String storageRoot = 'trooper:';

  /// Prefix shared by the [storageKey] of every query in [namespace].
  ///
  /// Used to find all persisted entries of a namespace, including those
  /// written in earlier sessions.
  static String storagePrefix(String namespace) =>
      '$storageRoot$storageKeyVersion:${Uri.encodeComponent(namespace)}:';

  /// Generates a deterministic key suitable for persistence backends
  /// (Filesystem, SharedPreferences, SQLite, Redis).
  ///
  /// Layout: `trooper:<version>:<name>:<parameter>[:<key>]`, each segment
  /// URI-encoded. Values are taken from their `toString()`, which must
  /// therefore be stable across sessions and distinct for unequal values. See
  /// [hasStableStorageKey].
  ///
  /// The fields of positional records such as `('news', 3)` are encoded one by
  /// one. A record with named fields is encoded as a whole, field names
  /// included. Release builds with `--obfuscate` rename these fields in every
  /// build, so an app update no longer finds the entries of `(page: 3)`. Use
  /// positional parameters for persisted queries of obfuscated apps.
  String get storageKey {
    final buffer = StringBuffer(storagePrefix(name))
      ..write(_encodeSegment(parameter));
    if (isKeyed) buffer.write(':${_encodeSegment(key)}');
    return buffer.toString();
  }

  /// Encodes [value] without `:`, and the fields of a positional record
  /// separated by a `,` that no encoded field contains.
  static String _encodeSegment(Object? value) => switch (value) {
    null => '@null',
    () => '()',
    (final a,) => _encodeFields([a]),
    (final a, final b) => _encodeFields([a, b]),
    (final a, final b, final c) => _encodeFields([a, b, c]),
    (final a, final b, final c, final d) => _encodeFields([a, b, c, d]),
    (final a, final b, final c, final d, final e) => _encodeFields([
      a,
      b,
      c,
      d,
      e,
    ]),
    (final a, final b, final c, final d, final e, final f) => _encodeFields([
      a,
      b,
      c,
      d,
      e,
      f,
    ]),
    Record() => '${Uri.encodeComponent('$value')}${_nullFieldsOf(value)}',
    _ => Uri.encodeComponent('$value'),
  };

  /// Tells a named field that is `null` from one with the text 'null', which
  /// look the same in `toString()`.
  static String _nullFieldsOf(Record record) => [
    for (final match in RegExp(
      r'\bNull (\w+)',
    ).allMatches('${record.runtimeType}'))
      '@${match[1]}',
  ].join();

  static String _encodeFields(List<Object?> fields) =>
      '(${fields.map(_encodeSegment).join(',')})';

  /// Whether [storageKey] can identify this query across sessions.
  ///
  /// `false` if unequal values would share one [storageKey]: the parameter or
  /// key is a closure, or its `toString()` shows only its type, such as
  /// `Instance of 'Filter'`. Troopers skip L2 storage for such keys.
  ///
  /// Use a record of simple values such as `(page: 1)`, or override `toString()`.
  /// Classes of `package:equatable` need `stringify => true`, because release
  /// builds otherwise print only the type.
  bool get hasStableStorageKey => _isStable(parameter) && _isStable(key);

  static bool _isStable(Object? value) => switch (value) {
    null || () || String() || num() || bool() || Enum() => true,
    (final a,) => _isStable(a),
    (final a, final b) => _isStable(a) && _isStable(b),
    (final a, final b, final c) => [a, b, c].every(_isStable),
    _ => _tellsApart('$value', value.runtimeType),
  };

  /// Whether [text], the `toString()` of an object of [type], contains its data.
  static bool _tellsApart(String text, Type type) {
    if (text.contains("Instance of '") || text.contains('Closure: ')) {
      return false;
    }
    final bareClassName = _bareClassNames[type] ??= _bareClassNameOf('$type');
    return !bareClassName.hasMatch(text) && !_repeatsField(text);
  }

  static final Map<Type, RegExp> _bareClassNames = {};

  /// Matches a class named in [type], such as `Filter` in `({Filter filter})`,
  /// that a text shows without any data: `(filter: Filter)`.
  static RegExp _bareClassNameOf(String type) {
    final names = {
      for (final match in RegExp(r'(?:^|[({<]|, )([\w$:]+)').allMatches(type))
        RegExp.escape(match[1]!),
    }.difference(_coreTypes);
    return RegExp(
      names.isEmpty
          ? r'(?!)'
          : '(?:^|[(\\[{]|[:,] )(?:${names.join('|')})(?:<.+>)?(?=[)\\]},]|\$)',
    );
  }

  static const Set<String> _coreTypes = {
    ...{'String', 'int', 'double', 'num', 'bool', 'Null'},
    ...{'DateTime', 'Duration', 'List', 'Set', 'Map'},
  };

  static final RegExp _brackets = RegExp(r'([(\[{])|[)\]}]|, (\w+): ');

  /// Whether a field name occurs twice in the record [text], because a value
  /// such as '1, b: 2' looks like the field b.
  static bool _repeatsField(String text) {
    final names = <String>{};
    var depth = 0;
    for (final match in _brackets.allMatches(text)) {
      if (match[2] case final name?) {
        if (depth == 1 && !names.add(name)) return true;
      } else {
        depth += match[1] == null ? -1 : 1;
      }
    }
    return false;
  }

  /// Checks whether [storageKey] belongs to an entry of [namespace] for the
  /// entity [entityKey], whatever its parameter.
  static bool storageKeyMatchesEntity(
    String storageKey, {
    required String namespace,
    required Object entityKey,
  }) =>
      storageEntity(storageKey, namespace: namespace) ==
      encodeEntity(entityKey);

  /// How [entityKey] is written in a [storageKey].
  @internal
  static String encodeEntity(Object entityKey) => _encodeSegment(entityKey);

  /// The [encodeEntity] form of the entity key in [storageKey], or `null` if it
  /// has none or belongs to another namespace.
  @internal
  static String? storageEntity(String storageKey, {required String namespace}) {
    final prefix = storagePrefix(namespace);
    if (!storageKey.startsWith(prefix)) return null;
    final segments = storageKey.substring(prefix.length).split(':');
    return segments.length == 2 ? segments.last : null;
  }

  /// Formatted representation of this query key for logging and diagnostics.
  String describe() {
    final buffer = StringBuffer('QueryKey($name');
    if (parameter != const ()) buffer.write(', parameter: $parameter');
    if (key != null) buffer.write(', key: $key');
    buffer.write(')');
    return buffer.toString();
  }
}
