// Run by K-10 and K-11 in two time zones.
import 'package:trooper/trooper.dart';

void main(List<String> args) => print(switch (args) {
  ['write'] => TrooperCodec.dateTime.encode(
    DateTime.fromMillisecondsSinceEpoch(0),
  ),
  ['read', final text] =>
    TrooperCodec.dateTime.decode(text).millisecondsSinceEpoch,
  ['writeEntry'] => StorageEnvelope(
    payload: '',
    createdAt: DateTime.now(),
    expiresAt: DateTime.now().subtract(const Duration(hours: 1)),
  ).encode(),
  ['readEntry', final text] => StorageEnvelope.decode(text).isExpired,
  _ => throw ArgumentError(args),
});
