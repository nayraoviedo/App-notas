import 'dart:math' as math;

/// Formato que se aplica solo a un tramo del texto de un [TextItem].
///
/// Los campos nulos heredan el estilo general del texto. Un `false` explícito
/// sí pisa el estilo general (sirve para quitar negrita dentro de un texto
/// que ya es negrita). [fontSet] distingue "sin cambio de fuente" de "fuente
/// del sistema" (font nula).
class TextRun {
  const TextRun({
    required this.start,
    required this.end,
    this.bold,
    this.italic,
    this.underline,
    this.strike,
    this.color,
    this.size,
    this.font,
    this.fontSet = false,
  });

  /// Desde este índice (incluido).
  final int start;

  /// Hasta este índice (excluido).
  final int end;

  final bool? bold;
  final bool? italic;
  final bool? underline;
  final bool? strike;
  final int? color;
  final double? size;
  final String? font;
  final bool fontSet;

  bool get hasOverrides =>
      bold != null ||
      italic != null ||
      underline != null ||
      strike != null ||
      color != null ||
      size != null ||
      fontSet;

  TextRun withRange(int newStart, int newEnd) => TextRun(
        start: newStart,
        end: newEnd,
        bold: bold,
        italic: italic,
        underline: underline,
        strike: strike,
        color: color,
        size: size,
        font: font,
        fontSet: fontSet,
      );

  /// Este tramo con el color general (quita el color propio).
  TextRun withoutColor() => TextRun(
        start: start,
        end: end,
        bold: bold,
        italic: italic,
        underline: underline,
        strike: strike,
        size: size,
        font: font,
        fontSet: fontSet,
      );

  /// Aplica [patch] encima de este tramo. Los campos nulos del patch no
  /// cambian nada.
  TextRun mergedWith(TextRun patch) => TextRun(
        start: start,
        end: end,
        bold: patch.bold ?? bold,
        italic: patch.italic ?? italic,
        underline: patch.underline ?? underline,
        strike: patch.strike ?? strike,
        color: patch.color ?? color,
        size: patch.size ?? size,
        font: patch.fontSet ? patch.font : font,
        fontSet: fontSet || patch.fontSet,
      );

  bool sameStyle(TextRun other) =>
      bold == other.bold &&
      italic == other.italic &&
      underline == other.underline &&
      strike == other.strike &&
      color == other.color &&
      size == other.size &&
      fontSet == other.fontSet &&
      font == other.font;

  Map<String, Object?> toJson() => {
        's': start,
        'e': end,
        if (bold != null) 'b': bold,
        if (italic != null) 'i': italic,
        if (underline != null) 'u': underline,
        if (strike != null) 'k': strike,
        if (color != null) 'c': color,
        if (size != null) 'z': size,
        if (fontSet) 'f': font,
      };

  static TextRun? fromJson(Map<String, Object?> j) {
    final start = (j['s'] as num?)?.toInt();
    final end = (j['e'] as num?)?.toInt();
    if (start == null || end == null || end <= start) return null;
    return TextRun(
      start: start,
      end: end,
      bold: j['b'] as bool?,
      italic: j['i'] as bool?,
      underline: j['u'] as bool?,
      strike: j['k'] as bool?,
      color: j['c'] as int?,
      size: (j['z'] as num?)?.toDouble(),
      font: j['f'] as String?,
      fontSet: j.containsKey('f'),
    );
  }
}

/// Deja los tramos ordenados, dentro del texto y sin adornos vacíos.
List<TextRun> normalizeTextRuns(List<TextRun> runs, int textLength) {
  if (textLength < 0) textLength = 0;
  final clean = <TextRun>[];
  for (final r in runs) {
    final s = r.start.clamp(0, textLength);
    final e = r.end.clamp(0, textLength);
    if (e <= s || !r.hasOverrides) continue;
    clean.add(r.withRange(s, e));
  }
  clean.sort((a, b) => a.start != b.start ? a.start - b.start : a.end - b.end);

  final out = <TextRun>[];
  for (var r in clean) {
    if (out.isNotEmpty) {
      final last = out.last;
      if (r.start < last.end) {
        if (r.end <= last.end) continue;
        r = r.withRange(last.end, r.end);
      }
      if (r.start == last.end && last.sameStyle(r)) {
        out[out.length - 1] = last.withRange(last.start, r.end);
        continue;
      }
    }
    out.add(r);
  }
  return out;
}

/// Aplica [patch] a [start, end) sobre los tramos existentes, rellenando los
/// huecos que no tenían formato propio.
List<TextRun> applyTextRunFormat(
  List<TextRun> runs,
  int start,
  int end,
  TextRun patch,
  int textLength,
) {
  if (!patch.hasOverrides) return normalizeTextRuns(runs, textLength);
  final from = start.clamp(0, textLength);
  final to = end.clamp(0, textLength);
  if (to <= from) return normalizeTextRuns(runs, textLength);

  final result = <TextRun>[];
  for (final r in runs) {
    if (r.end <= from || r.start >= to) {
      result.add(r);
      continue;
    }
    if (r.start < from) result.add(r.withRange(r.start, from));
    final innerStart = math.max(r.start, from);
    final innerEnd = math.min(r.end, to);
    result.add(r
        .withRange(innerStart, innerEnd)
        .mergedWith(patch.withRange(innerStart, innerEnd)));
    if (r.end > to) result.add(r.withRange(to, r.end));
  }

  // Huecos dentro de la selección: el texto sin formato propio también recibe
  // el cambio.
  final covered = <List<int>>[];
  for (final r in runs) {
    final a = math.max(r.start, from);
    final b = math.min(r.end, to);
    if (b > a) covered.add([a, b]);
  }
  covered.sort((a, b) => a[0] != b[0] ? a[0] - b[0] : a[1] - b[1]);
  var cursor = from;
  for (final c in covered) {
    if (c[0] > cursor) result.add(patch.withRange(cursor, c[0]));
    cursor = math.max(cursor, c[1]);
  }
  if (cursor < to) result.add(patch.withRange(cursor, to));

  return normalizeTextRuns(result, textLength);
}

/// Desplaza los tramos cuando el texto cambia (insertar o borrar). Lo que se
/// escribe dentro de un tramo hereda ese tramo.
List<TextRun> adjustTextRunsForEdit(
  List<TextRun> runs,
  String oldText,
  String newText,
) {
  if (runs.isEmpty || oldText == newText) return normalizeTextRuns(runs, newText.length);

  final oldLength = oldText.length;
  final newLength = newText.length;
  final minLength = math.min(oldLength, newLength);

  var prefix = 0;
  while (prefix < minLength &&
      oldText.codeUnitAt(prefix) == newText.codeUnitAt(prefix)) {
    prefix++;
  }
  var suffix = 0;
  while (suffix < minLength - prefix &&
      oldText.codeUnitAt(oldLength - 1 - suffix) ==
          newText.codeUnitAt(newLength - 1 - suffix)) {
    suffix++;
  }

  final oldChangedEnd = oldLength - suffix;
  final delta = newLength - oldLength;
  // Inserción pura: lo escrito en el borde no se mete en el tramo vecino;
  // lo escrito dentro de un tramo sí hereda su formato.
  final insertion = delta > 0 && oldChangedEnd == prefix;

  int mapStart(int offset) {
    if (insertion) return offset < prefix ? offset : offset + delta;
    if (offset <= prefix) return offset;
    if (offset >= oldChangedEnd) return offset + delta;
    return prefix;
  }

  int mapEnd(int offset) {
    if (insertion) return offset <= prefix ? offset : offset + delta;
    if (offset <= prefix) return offset;
    if (offset >= oldChangedEnd) return offset + delta;
    return prefix;
  }

  final result = <TextRun>[];
  for (final r in runs) {
    final start = mapStart(r.start);
    final end = mapEnd(r.end);
    if (end <= start) continue;
    result.add(r.withRange(start, end));
  }
  return normalizeTextRuns(result, newLength);
}
