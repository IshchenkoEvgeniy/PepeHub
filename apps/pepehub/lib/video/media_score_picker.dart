import 'package:flutter/material.dart';

import 'media_episodes.dart';

/// Scores from 1 to 10 with a shade: «−», none or «+» (7+, 9−). The shade
/// applies to the score chosen next and to the one already chosen.
class MediaScorePicker extends StatefulWidget {
  final num? value;
  final ValueChanged<num> onPicked;

  /// «Нет» before the scores, for the editor; the rating dialog has its
  /// own «Без оценки».
  final VoidCallback? onClear;
  final bool enabled;

  /// The editor: a new shade changes the score already chosen. The dialog
  /// closes on a score, so there the shade waits for one.
  final bool shadeChangesValue;

  /// Keys of the score chips: `<keyPrefix>:<score>`.
  final String keyPrefix;
  const MediaScorePicker({
    super.key,
    required this.value,
    required this.onPicked,
    this.onClear,
    this.enabled = true,
    this.shadeChangesValue = false,
    this.keyPrefix = 'media-rate',
  });

  @override
  State<MediaScorePicker> createState() => _MediaScorePickerState();
}

class _MediaScorePickerState extends State<MediaScorePicker> {
  late int shade = widget.value == null ? 0 : mediaScoreParts(widget.value!).$2;

  @override
  Widget build(BuildContext context) {
    final current = widget.value == null
        ? null
        : mediaScoreParts(widget.value!);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        SegmentedButton<int>(
          key: const ValueKey('media-score-shade'),
          showSelectedIcon: false,
          style: SegmentedButton.styleFrom(
            visualDensity: VisualDensity.compact,
          ),
          segments: const [
            ButtonSegment(value: -1, label: Text('−'), tooltip: 'С минусом'),
            ButtonSegment(value: 0, label: Text('Ровно')),
            ButtonSegment(value: 1, label: Text('+'), tooltip: 'С плюсом'),
          ],
          selected: {shade},
          onSelectionChanged: !widget.enabled
              ? null
              : (value) {
                  setState(() => shade = value.single);
                  // A score already chosen takes the new shade at once.
                  if (current case (final whole, _)?
                      when widget.shadeChangesValue) {
                    widget.onPicked(mediaScoreOf(whole, shade));
                  }
                },
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            if (widget.onClear != null)
              ChoiceChip(
                key: const ValueKey('media-score-none'),
                label: const Text('Нет'),
                selected: widget.value == null,
                onSelected: widget.enabled ? (_) => widget.onClear!() : null,
              ),
            for (var score = 1; score <= 10; score++)
              ChoiceChip(
                key: ValueKey('${widget.keyPrefix}:$score'),
                label: Text(mediaScoreText(mediaScoreOf(score, shade))),
                selected: current?.$1 == score,
                onSelected: widget.enabled
                    ? (_) => widget.onPicked(mediaScoreOf(score, shade))
                    : null,
              ),
          ],
        ),
      ],
    );
  }
}
