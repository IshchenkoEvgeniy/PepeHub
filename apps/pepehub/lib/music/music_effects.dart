import 'dart:convert';

import 'package:flutter/material.dart';

import '../data/repository.dart';
import '../ui/shelf_components.dart';

/// Loudness from ReplayGain tags: off, per track, or per album so quiet and
/// loud songs of one record keep their difference.
enum MusicReplayGain {
  off('Выключено'),
  track('По треку'),
  album('По альбому');

  final String label;
  const MusicReplayGain(this.label);
}

/// Centre frequencies of the ten equalizer bands, an octave apart.
const musicEqualizerBands = [
  31,
  62,
  125,
  250,
  500,
  1000,
  2000,
  4000,
  8000,
  16000,
];

/// Gains of [musicEqualizerBands] in dB, by preset name.
const musicEqualizerPresets = <String, List<double>>{
  'Ровно': [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  'Басы': [6, 5, 4, 2, 0, 0, 0, 0, 0, 0],
  'Меньше басов': [-6, -5, -4, -2, 0, 0, 0, 0, 0, 0],
  'Высокие': [0, 0, 0, 0, 0, 1, 2, 4, 5, 6],
  'Голос': [-3, -2, -1, 1, 3, 4, 3, 1, 0, -1],
  'Рок': [5, 4, 2, 0, -1, -1, 1, 3, 4, 5],
  'Поп': [-1, 1, 3, 4, 3, 1, 0, 0, 1, 1],
  'Электроника': [5, 4, 1, 0, -2, 1, 0, 2, 4, 5],
  'Классика': [4, 3, 2, 1, 0, 0, 0, 1, 2, 3],
  'Тихо ночью': [-4, -3, -1, 0, 1, 2, 1, 0, -2, -4],
};

/// Equalizer gains are kept within this many dB either way.
const musicEqualizerLimit = 12.0;

/// How music sounds: ReplayGain and the equalizer. Applied to music only;
/// videos, courses and audiobooks play untouched. Device-local.
@immutable
class MusicAudioEffects {
  final MusicReplayGain replayGain;

  /// Gain added on top of ReplayGain, in dB: tags aim lower than most
  /// masters, so tracks without them can sound louder.
  final double preampDb;
  final bool equalizer;

  /// Gains of [musicEqualizerBands] in dB.
  final List<double> gains;
  const MusicAudioEffects({
    this.replayGain = MusicReplayGain.off,
    this.preampDb = 0,
    this.equalizer = false,
    this.gains = const [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  });

  static const none = MusicAudioEffects();
  static const storageKey = 'music-audio-effects';

  bool get flat => gains.every((gain) => gain == 0);

  /// The preset these gains match, if any.
  String? get preset {
    for (final entry in musicEqualizerPresets.entries) {
      var same = true;
      for (var i = 0; i < gains.length; i++) {
        if ((entry.value[i] - gains[i]).abs() > .01) same = false;
      }
      if (same) return entry.key;
    }
    return null;
  }

  /// mpv's audio filter chain: one peaking band per frequency, or empty.
  String get audioFilter {
    if (!equalizer || flat) return '';
    final bands = [
      for (var i = 0; i < musicEqualizerBands.length; i++)
        if (gains[i] != 0)
          'equalizer=f=${musicEqualizerBands[i]}:t=o:w=1:g=${gains[i].toStringAsFixed(1)}',
    ];
    return 'lavfi=[${bands.join(',')}]';
  }

  MusicAudioEffects copyWith({
    MusicReplayGain? replayGain,
    double? preampDb,
    bool? equalizer,
    List<double>? gains,
  }) => MusicAudioEffects(
    replayGain: replayGain ?? this.replayGain,
    preampDb: preampDb ?? this.preampDb,
    equalizer: equalizer ?? this.equalizer,
    gains: gains ?? this.gains,
  );

  Map<String, Object> toJson() => {
    'replayGain': replayGain.name,
    'preampDb': preampDb,
    'equalizer': equalizer,
    'gains': gains,
  };

  /// Unknown or damaged values fall back to no effect.
  factory MusicAudioEffects.fromJson(Object? json) {
    if (json is! Map) return none;
    double clamp(Object? value, double limit) {
      final number = value is num ? value.toDouble() : 0.0;
      return number.isFinite ? number.clamp(-limit, limit) : 0;
    }

    final gains = json['gains'];
    return MusicAudioEffects(
      replayGain:
          MusicReplayGain.values
              .where((mode) => mode.name == json['replayGain'])
              .firstOrNull ??
          MusicReplayGain.off,
      preampDb: clamp(json['preampDb'], 15),
      equalizer: json['equalizer'] == true,
      gains: gains is List && gains.length == musicEqualizerBands.length
          ? List.unmodifiable([
              for (final gain in gains) clamp(gain, musicEqualizerLimit),
            ])
          : none.gains,
    );
  }

  static Future<MusicAudioEffects> load(Repository repository) async {
    try {
      final raw = await repository.meta(storageKey);
      return raw == null ? none : MusicAudioEffects.fromJson(jsonDecode(raw));
    } catch (_) {
      return none;
    }
  }

  Future<void> save(Repository repository) =>
      repository.setMeta(storageKey, jsonEncode(toJson()));

  @override
  bool operator ==(Object other) =>
      other is MusicAudioEffects &&
      other.replayGain == replayGain &&
      other.preampDb == preampDb &&
      other.equalizer == equalizer &&
      _same(other.gains, gains);

  static bool _same(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(replayGain, preampDb, equalizer, Object.hashAll(gains));
}

String _db(double value) =>
    '${value > 0 ? '+' : ''}${value.toStringAsFixed(value == value.roundToDouble() ? 0 : 1)} дБ';

/// «Звук»: ReplayGain and the equalizer. Every change is heard at once
/// through [onChanged] and saved when the sheet closes.
class MusicEffectsSheet extends StatefulWidget {
  final MusicAudioEffects initial;
  final Future<void> Function(MusicAudioEffects) onChanged;
  const MusicEffectsSheet({
    super.key,
    required this.initial,
    required this.onChanged,
  });

  @override
  State<MusicEffectsSheet> createState() => _MusicEffectsSheetState();
}

class _MusicEffectsSheetState extends State<MusicEffectsSheet> {
  late MusicAudioEffects effects = widget.initial;
  String? error;

  Future<void> _set(MusicAudioEffects next) async {
    setState(() {
      effects = next;
      error = null;
    });
    try {
      await widget.onChanged(next);
    } catch (e) {
      if (mounted) setState(() => error = 'Не удалось применить: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final preset = effects.preset;
    return SafeArea(
      child: SingleChildScrollView(
        key: const ValueKey('music-effects'),
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Звук', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              'Только для музыки: видео, курсы и аудиокниги звучат как прежде.',
              style: TextStyle(color: palette.muted, fontSize: 12.5),
            ),
            const SizedBox(height: 16),
            Text(
              'Выравнивание громкости (ReplayGain)',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            SegmentedButton<MusicReplayGain>(
              showSelectedIcon: false,
              key: const ValueKey('music-replaygain'),
              segments: [
                for (final mode in MusicReplayGain.values)
                  ButtonSegment(
                    value: mode,
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(mode.label, maxLines: 1),
                    ),
                  ),
              ],
              selected: {effects.replayGain},
              onSelectionChanged: (value) =>
                  _set(effects.copyWith(replayGain: value.first)),
            ),
            const SizedBox(height: 4),
            Text(
              'Работает для файлов с тегами ReplayGain: их добавляют foobar2000, '
              'MusicBrainz Picard и другие программы. «По альбому» сохраняет '
              'разницу громкости между песнями одного альбома.',
              style: TextStyle(color: palette.muted, fontSize: 12),
            ),
            if (effects.replayGain != MusicReplayGain.off)
              Row(
                children: [
                  const Text('Усиление'),
                  Expanded(
                    child: Slider(
                      key: const ValueKey('music-preamp'),
                      value: effects.preampDb,
                      min: -15,
                      max: 15,
                      divisions: 30,
                      label: _db(effects.preampDb),
                      onChanged: (value) => setState(
                        () => effects = effects.copyWith(preampDb: value),
                      ),
                      onChangeEnd: (value) =>
                          _set(effects.copyWith(preampDb: value)),
                    ),
                  ),
                  SizedBox(width: 56, child: Text(_db(effects.preampDb))),
                ],
              ),
            const Divider(height: 28),
            SwitchListTile(
              key: const ValueKey('music-equalizer'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Эквалайзер'),
              subtitle: Text(
                effects.equalizer ? (preset ?? 'Свои настройки') : 'Выключен',
              ),
              value: effects.equalizer,
              onChanged: (value) => _set(effects.copyWith(equalizer: value)),
            ),
            if (effects.equalizer) ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final entry in musicEqualizerPresets.entries)
                    ChoiceChip(
                      key: ValueKey('music-eq-preset:${entry.key}'),
                      label: Text(entry.key),
                      selected: preset == entry.key,
                      onSelected: (_) => _set(
                        effects.copyWith(gains: List.unmodifiable(entry.value)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 220,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < musicEqualizerBands.length; i++)
                      Expanded(
                        child: Column(
                          children: [
                            Text(
                              effects.gains[i] == 0
                                  ? '0'
                                  : effects.gains[i].toStringAsFixed(0),
                              style: const TextStyle(fontSize: 11),
                            ),
                            Expanded(
                              child: RotatedBox(
                                quarterTurns: 3,
                                child: Slider(
                                  key: ValueKey('music-eq-band:$i'),
                                  value: effects.gains[i],
                                  min: -musicEqualizerLimit,
                                  max: musicEqualizerLimit,
                                  divisions: 24,
                                  onChanged: (value) => setState(
                                    () => effects = effects.copyWith(
                                      gains: List.unmodifiable([
                                        for (
                                          var j = 0;
                                          j < effects.gains.length;
                                          j++
                                        )
                                          j == i ? value : effects.gains[j],
                                      ]),
                                    ),
                                  ),
                                  onChangeEnd: (_) => _set(effects),
                                ),
                              ),
                            ),
                            Text(
                              musicEqualizerBands[i] >= 1000
                                  ? '${musicEqualizerBands[i] ~/ 1000}k'
                                  : '${musicEqualizerBands[i]}',
                              style: TextStyle(
                                fontSize: 10.5,
                                color: palette.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
