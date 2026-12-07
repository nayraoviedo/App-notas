import 'package:app_notas/features/drawing/application/text_style_apply.dart';
import 'package:app_notas/features/drawing/domain/drawing.dart';
import 'package:app_notas/features/drawing/domain/text_run.dart';
import 'package:app_notas/features/drawing/presentation/widgets/canvas_item_view.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('la barra cambia solo el tramo seleccionado y deja el resto igual', () {
    const item = TextItem(id: 't', x: 0, y: 0, text: 'Hola mundo');
    final shown = textItemForBar(item, 0);
    final next = shown.copyWith(bold: true, color: 0xFF123456);
    final updated = applyItemStyleChange(
      item: item,
      shown: shown,
      next: next,
      selStart: 0,
      selEnd: 4,
      text: item.text,
    );

    expect(updated.text, 'Hola mundo');
    expect(updated.bold, isFalse);
    expect(updated.color, item.color);
    expect(updated.runs, hasLength(1));
    expect(updated.runs.single.start, 0);
    expect(updated.runs.single.end, 4);
    expect(updated.runs.single.bold, isTrue);
    expect(updated.runs.single.color, 0xFF123456);

    final span = buildTextRunsSpan(text: updated.text, item: updated);
    final children = span.children!.cast<TextSpan>();
    expect(children[0].style!.fontWeight, FontWeight.bold);
    expect(children[0].style!.color, const Color(0xFF123456));
    expect(children[1].text, ' mundo');
    expect(children[1].style!.fontWeight, FontWeight.normal);
    expect(children[1].style!.color, Color(item.color));
  });

  test('sin selección la barra cambia todo el texto y limpia los tramos', () {
    const item = TextItem(
      id: 't',
      x: 0,
      y: 0,
      text: 'Hola mundo',
      runs: [TextRun(start: 0, end: 4, bold: true)],
    );
    final shown = textItemForBar(item, null);
    final next = shown.copyWith(italic: true);
    final updated = applyItemStyleChange(
      item: item,
      shown: shown,
      next: next,
      selStart: null,
      selEnd: null,
      text: item.text,
    );
    expect(updated.italic, isTrue);
    expect(updated.runs, isEmpty);
  });

  test('el formato por selección solo cambia el tramo elegido', () {
    const item = TextItem(id: 't', x: 0, y: 0, text: 'Hola mundo');
    final runs = applyTextRunFormat(
      item.runs,
      0,
      4,
      const TextRun(start: 0, end: 4, bold: true, color: 0xFFFF0000),
      10,
    );

    expect(runs, hasLength(1));
    expect(runs.single.start, 0);
    expect(runs.single.end, 4);
    expect(runs.single.bold, isTrue);
    expect(runs.single.color, 0xFFFF0000);

    final span = buildTextRunsSpan(
      text: item.text,
      item: item.copyWith(runs: runs),
    );
    final children = span.children!.cast<TextSpan>();
    expect(children[0].text, 'Hola');
    expect(children[0].style!.fontWeight, FontWeight.bold);
    expect(children[0].style!.color, const Color(0xFFFF0000));
    expect(children[1].text, ' mundo');
    expect(children[1].style!.fontWeight, FontWeight.normal);
  });

  test('un tramo sin negrita pisa la negrita general', () {
    const item = TextItem(id: 't', x: 0, y: 0, text: 'Uno dos', bold: true);
    final runs = applyTextRunFormat(
      item.runs,
      4,
      7,
      const TextRun(start: 4, end: 7, bold: false),
      7,
    );
    final span = buildTextRunsSpan(text: item.text, item: item.copyWith(runs: runs));
    final children = span.children!.cast<TextSpan>();
    expect(children[0].style!.fontWeight, FontWeight.bold);
    expect(children[1].style!.fontWeight, FontWeight.normal);
  });

  test('al insertar texto los tramos se desplazan y lo nuevo hereda el tramo', () {
    const run = TextRun(start: 0, end: 4, bold: true);
    final shifted = adjustTextRunsForEdit([run], 'Hola mundo', 'HolaXD mundo');
    // Se insertó justo al final de "Hola": el tramo no crece.
    expect(shifted.single.start, 0);
    expect(shifted.single.end, 4);

    final inside = adjustTextRunsForEdit([run], 'Hola mundo', 'HoXla mundo');
    expect(inside.single.start, 0);
    expect(inside.single.end, 5);

    // Insertar justo antes del tramo lo desplaza, no lo agranda.
    final before = adjustTextRunsForEdit([run], 'Hola mundo', 'XHola mundo');
    expect(before.single.start, 1);
    expect(before.single.end, 5);
  });

  test('al borrar texto los tramos se acortan y no quedan invertidos', () {
    const run = TextRun(start: 0, end: 4, bold: true);
    final shortened = adjustTextRunsForEdit([run], 'Hola mundo', 'Ho mundo');
    expect(shortened.single.start, 0);
    expect(shortened.single.end, 2);

    final gone = adjustTextRunsForEdit([run], 'Hola', '');
    expect(gone, isEmpty);
  });

  test('los tramos sobreviven a guardar y cargar la hoja', () {
    const item = TextItem(
      id: 't',
      x: 10,
      y: 20,
      text: 'Hola mundo',
      runs: [TextRun(start: 0, end: 4, bold: true, color: 0xFF00FF00)],
    );
    final back = CanvasItem.fromJson(item.toJson())! as TextItem;
    expect(back.text, 'Hola mundo');
    expect(back.runs, hasLength(1));
    expect(back.runs.single.start, 0);
    expect(back.runs.single.end, 4);
    expect(back.runs.single.bold, isTrue);
    expect(back.runs.single.color, 0xFF00FF00);
  });
}
