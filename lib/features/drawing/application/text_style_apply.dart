import '../domain/canvas_item.dart';
import '../domain/text_run.dart';

/// Tramo que cubre [index] (o null si el texto no tiene formato propio ahí).
TextRun? textRunAt(TextItem item, int index) {
  for (final run in item.runs) {
    if (index >= run.start && index < run.end) return run;
  }
  return null;
}

/// Copia del texto con el estilo que se ve en [index], para que la barra
/// muestre bien negrita, color, fuente y tamaño de la selección.
TextItem textItemForBar(TextItem item, int? index) {
  if (index == null) return item;
  final run = textRunAt(item, index.clamp(0, item.text.length));
  if (run == null) return item;
  return item.copyWith(
    bold: run.bold ?? item.bold,
    italic: run.italic ?? item.italic,
    underline: run.underline ?? item.underline,
    strike: run.strike ?? item.strike,
    color: run.color ?? item.color,
    size: run.size ?? item.size,
    font: run.fontSet ? run.font : item.font,
    clearFont: run.fontSet && run.font == null,
  );
}

bool sameItemStyle(TextItem a, TextItem b) =>
    a.bold == b.bold &&
    a.italic == b.italic &&
    a.underline == b.underline &&
    a.strike == b.strike &&
    a.color == b.color &&
    a.size == b.size &&
    a.font == b.font;

/// Aplica un cambio hecho en la barra: si hay selección ([selStart], [selEnd])
/// solo cambia ese tramo; si no, el texto completo (y borra los tramos).
///
/// [shown] es lo que la barra estaba mostrando antes del cambio y [next] lo
/// que devolvió el control tocado.
TextItem applyItemStyleChange({
  required TextItem item,
  required TextItem shown,
  required TextItem next,
  required int? selStart,
  required int? selEnd,
  required String text,
}) {
  final hasSelection =
      selStart != null && selEnd != null && selStart >= 0 && selEnd > selStart;
  if (!hasSelection) {
    final styleChanged = !sameItemStyle(next, item);
    return item.copyWith(
      text: text,
      bold: next.bold,
      italic: next.italic,
      underline: next.underline,
      strike: next.strike,
      color: next.color,
      size: next.size,
      font: next.font,
      clearFont: next.font == null && item.font != null,
      align: next.align,
      lineHeight: next.lineHeight,
      width: next.width,
      background: next.background,
      clearBackground: next.background == null && item.background != null,
      runs: styleChanged ? const [] : item.runs,
    );
  }

  final patch = TextRun(
    start: selStart,
    end: selEnd,
    bold: next.bold != shown.bold ? next.bold : null,
    italic: next.italic != shown.italic ? next.italic : null,
    underline: next.underline != shown.underline ? next.underline : null,
    strike: next.strike != shown.strike ? next.strike : null,
    color: next.color != shown.color ? next.color : null,
    size: next.size != shown.size ? next.size : null,
    font: next.font,
    fontSet: next.font != shown.font,
  );
  return item.copyWith(
    text: text,
    runs: applyTextRunFormat(item.runs, selStart, selEnd, patch, text.length),
    align: next.align,
    lineHeight: next.lineHeight,
    width: next.width,
    background: next.background,
    clearBackground: next.background == null && item.background != null,
  );
}
