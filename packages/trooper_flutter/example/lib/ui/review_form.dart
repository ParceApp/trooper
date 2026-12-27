import 'package:flutter/material.dart';
import 'package:trooper_flutter/trooper_flutter.dart';
import 'package:trooper_flutter_example/data/library_controller.dart';

/// Writes data. A failure keeps the form open with everything typed so far.
class ReviewForm extends StatefulWidget {
  const ReviewForm({required this.bookId, super.key});

  final int bookId;

  @override
  State<ReviewForm> createState() => _ReviewFormState();
}

class _ReviewFormState extends State<ReviewForm> {
  final _text = TextEditingController();
  int _stars = 5;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final library = context.trooper<LibraryController>();
    return Padding(
      padding: EdgeInsets.fromLTRB(
        24,
        24,
        24,
        24 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: TrooperMutationBuilder(
        library.addReview,
        onSuccess: (context, _) => Navigator.of(context).pop(),
        builder: (context, state, run) => Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 16,
          children: [
            TextField(
              controller: _text,
              decoration: InputDecoration(
                labelText: 'Your review',
                errorText: state.isError ? '${state.errorOrNull}' : null,
              ),
            ),
            SegmentedButton<int>(
              segments: [
                for (var stars = 1; stars <= 5; stars++)
                  ButtonSegment(value: stars, label: Text('$stars')),
              ],
              selected: {_stars},
              onSelectionChanged: (value) =>
                  setState(() => _stars = value.single),
            ),
            FilledButton(
              onPressed: state.isLoading
                  ? null
                  : () => run((
                      bookId: widget.bookId,
                      review: (text: _text.text, stars: _stars),
                    )),
              child: Text(state.isLoading ? 'Saving…' : 'Save'),
            ),
          ],
        ),
      ),
    );
  }
}
