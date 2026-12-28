import 'package:test/test.dart';
import 'package:trooper/trooper.dart';

void main() {
  test('onSuccess can reload only the key the mutation changed', () async {
    final loaded = <int>[];
    final comments = KeyedQueryTrooper<int, int, ()>(
      namespace: 'comments',
      fetch: (postId, _) async {
        loaded.add(postId);
        return postId;
      },
    );
    final add = TrooperMutation<int, ({int postId})>(
      namespace: 'add_comment',
      action: (p) async => p.postId,
      sideEffects: TrooperMutationSideEffects(
        onSuccess: (_, p) => comments.invalidateKey(p.postId),
      ),
    );
    addTearDown(comments.dispose);
    addTearDown(add.dispose);
    for (final postId in [1, 2]) {
      final screen = comments[postId]
          .watch(initialParameter: (), eager: true)
          .listen((_) {});
      addTearDown(screen.cancel);
    }
    await pumpEventQueue();

    await add((postId: 1));
    await pumpEventQueue();

    expect(loaded, [1, 2, 1]);
  });
}
