import 'dart:convert';

import 'package:flutter/services.dart';

/// What one version of PepeHub changed.
class ChangelogEntry {
  final String version, notes;
  final DateTime? date;
  const ChangelogEntry(this.version, this.notes, [this.date]);
}

/// Built from docs/releases by scripts/changelog.ts, newest first.
Future<List<ChangelogEntry>> loadChangelog([AssetBundle? bundle]) async {
  final data = await (bundle ?? rootBundle).load('assets/changelog.json');
  return [
    for (final entry in jsonDecode(utf8.decode(Uint8List.sublistView(data))))
      ChangelogEntry(
        entry['version'] as String,
        entry['notes'] as String,
        DateTime.tryParse(entry['date'] as String? ?? ''),
      ),
  ];
}

enum NoteKind { heading, bullet, text }

typedef NoteLine = ({NoteKind kind, String text});

/// Splits release notes into plain lines. The notes are Markdown, but only
/// headings, lists and emphasis are used; the window needs no more.
List<NoteLine> parseReleaseNotes(String notes) {
  final result = <NoteLine>[];
  var open = false;
  void add(NoteKind kind, String text) {
    final clean = _plain(text);
    if (clean.isNotEmpty) result.add((kind: kind, text: clean));
  }

  for (final (index, raw) in const LineSplitter().convert(notes).indexed) {
    final line = raw.trim();
    if (line.isEmpty ||
        line.startsWith('```') ||
        RegExp(r'^\|?[\s|:-]+$').hasMatch(line) ||
        // The version is above, the packages are below: not news.
        index == 0 && RegExp(r'^\W*PepeHub \d').hasMatch(line) ||
        RegExp(r'^Windows x64 и Android ARM64, сборка \d+').hasMatch(line)) {
      open = false;
      continue;
    }
    final heading =
        RegExp(r'^#+\s+(.+)$').firstMatch(line) ??
        RegExp(r'^\*\*([^*]+)\*\*:?$').firstMatch(line);
    if (heading != null) {
      add(NoteKind.heading, heading[1]!);
      open = false;
      continue;
    }
    final bullet = RegExp(r'^(?:[-*•]|\d+[.)])\s+(.+)$').firstMatch(line);
    if (bullet != null) {
      add(NoteKind.bullet, bullet[1]!);
      open = true;
    } else if (open && result.isNotEmpty) {
      // A line wrapped by hand goes on.
      final last = result.removeLast();
      result.add((kind: last.kind, text: '${last.text} ${_plain(line)}'));
    } else {
      add(NoteKind.text, line);
      open = true;
    }
  }
  return result;
}

String _plain(String text) => text
    .replaceAll('&nbsp;', ' ')
    .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]*\)'), (m) => m[1]!)
    .replaceAllMapped(RegExp(r'\*\*(.+?)\*\*'), (m) => m[1]!)
    .replaceAll('`', '')
    .replaceAllMapped(RegExp(r'\\([^\w\s])'), (m) => m[1]!)
    .replaceAll(RegExp(r'^\||\|$'), '')
    .replaceAll(RegExp(r'\s*\|\s*'), ' · ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();
