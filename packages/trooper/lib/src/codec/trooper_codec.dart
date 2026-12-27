import 'dart:convert';

import 'package:meta/meta.dart';
import 'package:trooper/src/error/trooper_exception.dart';
import 'package:trooper/src/storage/persistable.dart';

/// Converts data of type [T] to and from the [String] a `StorageBackend` holds.
///
/// Most troopers need no codec: `persist: storage.json(User.fromJson)` picks it
/// (see `Persistence`). Use a codec to combine types or for a format of your own:
///
/// ```dart
/// persist: .to(storage, .list(.integer))
/// persist: .to(storage, .map(keyCodec: .string, valueCodec: .model(User.fromJson)))
/// persist: .to(
///   storage,
///   .custom(
///     to: (color) => color.value.toRadixString(16),
///     from: (text) => Color(int.parse(text, radix: 16)),
///   ),
/// )
/// ```
///
/// The encoded string is persisted as is (plain text). Do not rely on a codec for
/// confidentiality; encrypt in the backend instead (see `StorageBackend`).
///
/// Extends Dart's [Codec]. [encode] and [decode] report every failure as a
/// [TrooperCodecException] that carries the original error.
abstract final class TrooperCodec<T> extends Codec<T, String> {
  /// Private const constructor.
  const TrooperCodec._();

  /// Encodes [input] to a string.
  ///
  /// Throws a [TrooperCodecException] if encoding fails.
  @override
  String encode(T input) {
    try {
      return encoder.convert(input);
    } on TrooperCodecException {
      rethrow;
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(
        TrooperCodecException(
          'Failed to encode a value of type ${input.runtimeType}.',
          error: error,
          stackTrace: stackTrace,
        ),
        stackTrace,
      );
    }
  }

  /// Decodes [encoded] to a value of type [T].
  ///
  /// Throws a [TrooperCodecException] if decoding fails.
  @override
  T decode(String encoded) {
    try {
      return decoder.convert(encoded);
    } on TrooperCodecException {
      rethrow;
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(
        TrooperCodecException(
          'Failed to decode a value of type $T.',
          error: error,
          stackTrace: stackTrace,
        ),
        stackTrace,
      );
    }
  }

  /// Creates a custom [TrooperCodec] from inline [to] and [from] converter functions.
  static TrooperCodec<T> custom<T>({
    required String Function(T input) to,
    required T Function(String input) from,
  }) => _FunctionalCodec<T>(to: to, from: from);

  /// Pass-through codec for [String] values.
  static const TrooperCodec<String> string = _StringCodec();

  /// Codec serializing [int] values to and from decimal strings.
  static const TrooperCodec<int> integer = _IntCodec();

  /// Codec serializing [double] values to and from floating-point strings.
  static const TrooperCodec<double> doublePrecision = _DoubleCodec();

  /// Codec serializing [bool] values to and from `'true'` and `'false'`.
  static const TrooperCodec<bool> boolean = _BoolCodec();

  /// Codec serializing [DateTime] values to and from ISO-8601 strings.
  static const TrooperCodec<DateTime> dateTime = _DateTimeCodec();

  /// Codec for a model that implements [Persistable], as JSON.
  static TrooperCodec<T> model<T extends Object>(
    Persistable<T> Function(Map<String, dynamic> json) fromJson,
  ) => _JsonCodec<T>(
    fromJson: (json) => fromJson(json) as T,
    toJson: (value) => (value as Persistable<T>).toJson(),
  );

  /// Codec for any other type with a JSON representation.
  ///
  /// ```dart
  /// TrooperCodec.json(
  ///   fromJson: User.fromJson,
  ///   toJson: (user) => user.toJson(),
  /// )
  /// ```
  static TrooperCodec<T> json<T extends Object>({
    required T Function(Map<String, dynamic> json) fromJson,
    required Map<String, dynamic> Function(T value) toJson,
  }) => _JsonCodec<T>(fromJson: fromJson, toJson: toJson);

  /// Codec for an enum, by the name of its value.
  ///
  /// Decoding a name that is not in [values] fails, for example after a value
  /// was renamed.
  static TrooperCodec<T> enumeration<T extends Enum>(List<T> values) =>
      _FunctionalCodec<T>(to: (value) => value.name, from: values.byName);

  /// Codec for a [List] whose elements are encoded with [itemCodec].
  static TrooperCodec<List<T>> list<T>(TrooperCodec<T> itemCodec) =>
      _ListCodec<T>(itemCodec);

  /// Codec for a [Map] whose keys and values are encoded with [keyCodec] and
  /// [valueCodec].
  static TrooperCodec<Map<K, V>> map<K, V>({
    required TrooperCodec<K> keyCodec,
    required TrooperCodec<V> valueCodec,
  }) => _MapCodec<K, V>(keyCodec: keyCodec, valueCodec: valueCodec);

  /// This codec for the nullable type [S], which also encodes `null`.
  @internal
  TrooperCodec<S> orNull<S>() => _NullableCodec<S>(this as TrooperCodec<S>);
}

final class _FunctionalConverter<S, T> extends Converter<S, T> {
  const _FunctionalConverter(this._convert);
  final T Function(S input) _convert;

  @override
  T convert(S input) => _convert(input);
}

final class _FunctionalCodec<T> extends TrooperCodec<T> {
  const _FunctionalCodec({required this.to, required this.from}) : super._();
  final String Function(T input) to;
  final T Function(String input) from;

  @override
  Converter<T, String> get encoder => _FunctionalConverter(to);

  @override
  Converter<String, T> get decoder => _FunctionalConverter(from);
}

final class _StringCodec extends TrooperCodec<String> {
  const _StringCodec() : super._();

  @override
  Converter<String, String> get encoder =>
      const _FunctionalConverter(_identity);

  @override
  Converter<String, String> get decoder =>
      const _FunctionalConverter(_identity);

  static String _identity(String s) => s;
}

final class _IntCodec extends TrooperCodec<int> {
  const _IntCodec() : super._();

  @override
  Converter<int, String> get encoder =>
      const _FunctionalConverter(_intToString);

  @override
  Converter<String, int> get decoder => const _FunctionalConverter(int.parse);

  static String _intToString(int n) => n.toString();
}

final class _DoubleCodec extends TrooperCodec<double> {
  const _DoubleCodec() : super._();

  @override
  Converter<double, String> get encoder =>
      const _FunctionalConverter(_doubleToString);

  @override
  Converter<String, double> get decoder =>
      const _FunctionalConverter(double.parse);

  static String _doubleToString(double d) => d.toString();
}

final class _BoolCodec extends TrooperCodec<bool> {
  const _BoolCodec() : super._();

  @override
  Converter<bool, String> get encoder =>
      const _FunctionalConverter(_boolToString);

  @override
  Converter<String, bool> get decoder =>
      const _FunctionalConverter(_stringToBool);

  static String _boolToString(bool b) => b ? 'true' : 'false';
  static bool _stringToBool(String s) => s == 'true';
}

final class _DateTimeCodec extends TrooperCodec<DateTime> {
  const _DateTimeCodec() : super._();

  @override
  Converter<DateTime, String> get encoder =>
      const _FunctionalConverter(_dtToString);

  @override
  Converter<String, DateTime> get decoder =>
      const _FunctionalConverter(DateTime.parse);

  static String _dtToString(DateTime dt) => dt.toIso8601String();
}

final class _JsonCodec<T> extends TrooperCodec<T> {
  const _JsonCodec({required this.fromJson, required this.toJson}) : super._();
  final T Function(Map<String, dynamic> json) fromJson;
  final Map<String, dynamic> Function(T value) toJson;

  @override
  Converter<T, String> get encoder =>
      _FunctionalConverter((v) => jsonEncode(toJson(v)));

  @override
  Converter<String, T> get decoder => _FunctionalConverter(
    (s) => fromJson(jsonDecode(s) as Map<String, dynamic>),
  );
}

final class _ListCodec<T> extends TrooperCodec<List<T>> {
  const _ListCodec(this.itemCodec) : super._();
  final TrooperCodec<T> itemCodec;

  @override
  Converter<List<T>, String> get encoder => _FunctionalConverter(
    (list) => jsonEncode(list.map(itemCodec.encode).toList()),
  );

  @override
  Converter<String, List<T>> get decoder => _FunctionalConverter(
    (str) => (jsonDecode(str) as List<dynamic>)
        .map((e) => itemCodec.decode(e as String))
        .toList(),
  );
}

final class _MapCodec<K, V> extends TrooperCodec<Map<K, V>> {
  const _MapCodec({required this.keyCodec, required this.valueCodec})
    : super._();
  final TrooperCodec<K> keyCodec;
  final TrooperCodec<V> valueCodec;

  @override
  Converter<Map<K, V>, String> get encoder => _FunctionalConverter((map) {
    final encoded = <String, String>{};
    for (final entry in map.entries) {
      encoded[keyCodec.encode(entry.key)] = valueCodec.encode(entry.value);
    }
    return jsonEncode(encoded);
  });

  @override
  Converter<String, Map<K, V>> get decoder => _FunctionalConverter((str) {
    final decoded = jsonDecode(str) as Map<String, dynamic>;
    final result = <K, V>{};
    for (final entry in decoded.entries) {
      result[keyCodec.decode(entry.key)] = valueCodec.decode(
        entry.value as String,
      );
    }
    return result;
  });
}

/// Adds `null` to the values of [inner].
///
/// `null` is stored as [_marker]. An encoded value that starts with the marker
/// gets another one in front, so the two never mix.
final class _NullableCodec<T> extends TrooperCodec<T> {
  const _NullableCodec(this.inner) : super._();
  final TrooperCodec<T> inner;

  static const _marker = '\u0000';

  @override
  Converter<T, String> get encoder => _FunctionalConverter((value) {
    if (value == null) return _marker;
    final encoded = inner.encode(value);
    return encoded.startsWith(_marker) ? '$_marker$encoded' : encoded;
  });

  @override
  Converter<String, T> get decoder => _FunctionalConverter((encoded) {
    if (encoded == _marker) return null as T;
    return inner.decode(
      encoded.startsWith(_marker) ? encoded.substring(1) : encoded,
    );
  });
}
