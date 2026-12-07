import 'package:app_notas/features/drawing/application/drawing_controller.dart';
import 'package:app_notas/features/drawing/domain/drawing.dart';
import 'package:app_notas/features/drawing/presentation/widgets/text_item_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() {
    DrawingController.clearClipboard();
  });

  test('borrar selección quita objeto suelto (sticker, texto) o selección de lazo y se deshace', () {
    final c = DrawingController(Drawing.blank());
    c.addItem(const StickerItem(id: 'st1', x: 100, y: 100, sticker: 'star', width: 80, height: 80));
    c.addItem(const TextItem(id: 'tx1', x: 200, y: 200, text: 'Hola'));

    // Objeto suelto seleccionado (st1 queda seleccionado tras addItem? tx1 quedó seleccionado).
    expect(c.selectedItemId, 'tx1');
    expect(c.deleteAnySelection(), isTrue);
    expect(c.activeLayer.items.map((e) => e.id), ['st1']);
    expect(c.selectedItemId, isNull);

    c.undo();
    expect(c.activeLayer.items.map((e) => e.id), ['st1', 'tx1']);

    // Seleccionar sticker suelto y borrarlo.
    c.selectItem('st1');
    expect(c.deleteAnySelection(), isTrue);
    expect(c.activeLayer.items.map((e) => e.id), ['tx1']);
  });

  test('copiar, cortar y pegar funcionan con objetos, trazos y entre hojas', () {
    final c1 = DrawingController(Drawing.blank());
    c1.startStroke(const Offset(50, 50), null);
    c1.extendStroke(const Offset(120, 80), null);
    c1.endStroke();
    c1.addItem(const StickerItem(id: 'st1', x: 200, y: 200, sticker: 'heart', width: 90, height: 90));

    // Copiar sticker suelto y pegarlo dos veces.
    c1.selectItem('st1');
    expect(c1.copySelection(), isTrue);
    expect(c1.paste(), isTrue);
    expect(c1.activeLayer.items, hasLength(2));
    expect(c1.selectedItemId, isNot('st1'));
    expect(c1.activeLayer.items.last.x, 224);

    // Seleccionar todo y cortar.
    expect(c1.selectAll(), isTrue);
    expect(c1.mode, InputMode.select);
    expect(c1.selectedStrokes, {0});
    expect(c1.selectedItems, hasLength(2));
    expect(c1.cutSelection(), isTrue);
    expect(c1.activeLayer.strokes, isEmpty);
    expect(c1.activeLayer.items, isEmpty);

    // Pegar en otra hoja.
    final c2 = DrawingController(Drawing.blank());
    expect(c2.paste(), isTrue);
    expect(c2.activeLayer.strokes, hasLength(1));
    expect(c2.activeLayer.items, hasLength(2));
    expect(c2.hasStrokeSelection, isTrue);

    c2.clearSelection();
    expect(c2.hasStrokeSelection, isFalse);
    expect(c2.selectedItemId, isNull);
  });

  test('borrar con lazo quita trazos y objetos y se puede deshacer', () {
    final c = DrawingController(Drawing.blank());
    c.startStroke(const Offset(100, 100), null);
    c.extendStroke(const Offset(150, 120), null);
    c.endStroke();
    c.addItem(const StickerItem(id: 'st1', x: 150, y: 150, sticker: 'star', width: 40, height: 40));

    c.selectMode(InputMode.select);
    c.beginLasso(const Offset(50, 50));
    for (final p in const [Offset(300, 50), Offset(300, 300), Offset(50, 300)]) {
      c.extendLasso(p);
    }
    c.endLasso();
    expect(c.selectedStrokes, {0});
    expect(c.selectedItems, {'st1'});

    expect(c.deleteAnySelection(), isTrue);
    expect(c.activeLayer.strokes, isEmpty);
    expect(c.activeLayer.items, isEmpty);

    c.undo();
    expect(c.activeLayer.strokes, hasLength(1));
    expect(c.activeLayer.items, hasLength(1));
  });

  test('copiar/cortar/borrar y seleccionar todo respetan capa oculta', () {
    final c = DrawingController(Drawing.blank());
    c.addItem(const TextItem(id: 'tx1', x: 100, y: 100, text: 'Oculto'));
    c.selectItem('tx1');
    expect(c.copySelection(), isTrue);

    c.updateLayer(0, (l) => l.copyWith(visible: false));
    expect(c.selectAll(), isFalse);
    expect(c.cutSelection(), isFalse);
    expect(c.deleteAnySelection(), isFalse);
    // No hay otra capa visible donde pegar.
    expect(c.paste(), isFalse);
    expect(c.activeLayer.items, hasLength(1));
  });

  test('duplicar y quitar selección funcionan con un objeto suelto', () {
    final c = DrawingController(Drawing.blank());
    c.addItem(const StickerItem(id: 'st1', x: 100, y: 100, sticker: 'heart', width: 60, height: 60));
    c.selectItem('st1');
    c.duplicateAnySelection();
    expect(c.activeLayer.items, hasLength(2));
    expect(c.selectedItemId, isNotNull);
    expect(c.selectedItemId, isNot('st1'));

    c.clearSelection();
    expect(c.selectedItemId, isNull);
    expect(c.hasStrokeSelection, isFalse);
  });

  test('no corta, borra ni selecciona todo en una capa bloqueada', () {
    final c = DrawingController(Drawing.blank());
    c.addItem(const TextItem(id: 'tx1', x: 100, y: 100, text: 'Fijo'));
    c.updateLayer(0, (l) => l.copyWith(locked: true));

    c.selectItem('tx1');
    expect(c.selectAll(), isFalse);
    expect(c.cutSelection(), isFalse);
    expect(c.deleteAnySelection(), isFalse);
    expect(c.activeLayer.items, hasLength(1));
    // Sí permite copiar para pegar en otra capa/hoja.
    expect(c.copySelection(), isTrue);
  });

  testWidgets('la barra de texto mantiene el foco del cuadro al cambiar negrita, cursiva y tamaño',
      (tester) async {
    final focus = FocusNode();
    final ctl = TextEditingController(text: 'Hola');
    addTearDown(() {
      focus.dispose();
      ctl.dispose();
    });
    var item = const TextItem(id: 't1', x: 100, y: 100, text: 'Hola', size: 32);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Column(
              children: [
                TextField(controller: ctl, focusNode: focus, autofocus: true),
                TextStyleBar(
                  item: item,
                  onChanged: (next) => setState(() => item = next),
                  onDone: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(focus.hasFocus, isTrue);

    await tester.tap(find.byIcon(Icons.format_bold));
    await tester.pump();
    expect(item.bold, isTrue);
    expect(focus.hasFocus, isTrue);

    await tester.tap(find.byIcon(Icons.format_italic));
    await tester.pump();
    expect(item.italic, isTrue);
    expect(focus.hasFocus, isTrue);

    await tester.tap(find.byKey(const Key('text-size-plus')));
    await tester.pump();
    expect(item.size, 34);
    expect(focus.hasFocus, isTrue);
  });
}
