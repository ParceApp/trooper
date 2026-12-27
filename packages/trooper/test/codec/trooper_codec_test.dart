import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

final _throwsCodecException = throwsA(
  isA<TrooperCodecException>().having(
    (e) => e.error,
    'error',
    isA<FormatException>(),
  ),
);

void main() {
  group('TrooperCodec', () {
    test('string codec passes through unchanged', () {
      const codec = TrooperCodec.string;
      expect(codec.encode('hello'), 'hello');
      expect(codec.decode('hello'), 'hello');
    });

    test('integer codec encodes and decodes ints', () {
      const codec = TrooperCodec.integer;
      expect(codec.encode(42), '42');
      expect(codec.decode('42'), 42);
      expect(() => codec.decode('abc'), _throwsCodecException);
    });

    test('doublePrecision codec encodes and decodes doubles', () {
      const codec = TrooperCodec.doublePrecision;
      expect(codec.encode(3.1415), '3.1415');
      expect(codec.decode('3.1415'), closeTo(3.1415, 0.0001));
      expect(() => codec.decode('invalid'), _throwsCodecException);
    });

    test('boolean codec encodes and decodes booleans', () {
      const codec = TrooperCodec.boolean;
      expect(codec.encode(true), 'true');
      expect(codec.encode(false), 'false');
      expect(codec.decode('true'), isTrue);
      expect(codec.decode('false'), isFalse);
      expect(codec.decode('anything_else'), isFalse);
    });

    test('dateTime codec encodes to ISO-8601 and parses back', () {
      const codec = TrooperCodec.dateTime;
      final now = DateTime.utc(2026, 10, 8, 15, 30);
      final encoded = codec.encode(now);
      expect(encoded, now.toIso8601String());
      expect(codec.decode(encoded), now);
    });

    test('json codec serializes and deserializes objects', () {
      final codec = TrooperCodec.json(
        fromJson: _User.fromJson,
        toJson: (user) => user.toJson(),
      );

      const user = _User(id: 7, name: 'Alice');
      final decoded = codec.decode(codec.encode(user));

      expect(decoded.id, 7);
      expect(decoded.name, 'Alice');
      expect(() => codec.decode('{'), _throwsCodecException);
    });

    test('enumeration codec stores the name and rejects unknown ones', () {
      final codec = TrooperCodec.enumeration(_Mode.values);

      expect(codec.encode(_Mode.dark), 'dark');
      expect(codec.decode('dark'), _Mode.dark);
      expect(
        () => codec.decode('sepia'),
        throwsA(isA<TrooperCodecException>()),
      );
    });

    test('codecs nest with dot shorthands', () {
      const TrooperCodec<int> item = .integer;
      final TrooperCodec<Map<String, List<int>>> codec = .map(
        keyCodec: .string,
        valueCodec: .list(item),
      );

      const value = {
        'a': [1, 2],
        'b': <int>[],
      };
      expect(codec.decode(codec.encode(value)), value);
    });

    test('list codec encodes and decodes lists of primitives', () {
      final codec = TrooperCodec.list(TrooperCodec.integer);
      final list = [1, 2, 3, 42];
      final encoded = codec.encode(list);
      final decoded = codec.decode(encoded);

      expect(decoded, [1, 2, 3, 42]);
      expect(codec.decode('[]'), isEmpty);
    });

    test('map codec encodes and decodes key-value pairs', () {
      final codec = TrooperCodec.map(
        keyCodec: TrooperCodec.string,
        valueCodec: TrooperCodec.integer,
      );

      final map = {'a': 1, 'b': 2};
      final encoded = codec.encode(map);
      final decoded = codec.decode(encoded);

      expect(decoded, {'a': 1, 'b': 2});
      expect(codec.decode('{}'), isEmpty);
    });

    test('custom codec transforms using arbitrary functions', () {
      final codec = TrooperCodec.custom<int>(
        to: (val) => '0x${val.toRadixString(16)}',
        from: (str) => int.parse(str.replaceFirst('0x', ''), radix: 16),
      );

      expect(codec.encode(255), '0xff');
      expect(codec.decode('0xff'), 255);
    });
  });
}

class _User {
  const _User({required this.id, required this.name});

  factory _User.fromJson(Map<String, dynamic> json) =>
      _User(id: json['id'] as int, name: json['name'] as String);

  final int id;
  final String name;

  Map<String, dynamic> toJson() => {'id': id, 'name': name};
}

enum _Mode { light, dark }
