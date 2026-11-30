import 'dart:ui';

import 'package:app_notas/features/drawing/domain/drawing.dart';
import 'package:app_notas/features/video/application/video_sheet.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Size measure(TextItem t) =>
      Size(t.width, ((t.text.length / 40).ceil().clamp(1, 999)) * 40.0);

  test('pasa apuntes, notas y capturas a hojas rayadas listas para editar', () async {
    final copied = <String>[];
    final pages = await videoNotesToPages(
      title: 'Clase de biología',
      apuntesText: 'Introducción al tema\n[01:15] La célula procariota',
      entries: const [
        VideoSheetEntry(atMs: 75000, text: 'Revisar esquema del núcleo'),
        VideoSheetEntry(atMs: 130000, imagePath: '/tmp/captura.png'),
      ],
      measure: measure,
      imageSize: (_) async => const Size(1920, 1080),
      copyImage: (p) async {
        copied.add(p);
        return '/app/images/copia.png';
      },
    );

    expect(pages.length, 1);
    final pg = pages.single;
    expect(pg.paper.template, PaperTemplate.lined);
    final texts = pg.layers.single.items.whereType<TextItem>().map((t) => t.text).toList();
    expect(texts, contains('Clase de biología'));
    expect(texts, contains('Apuntes'));
    expect(texts, contains('[01:15] La célula procariota'));
    expect(texts, contains('Notas y capturas'));
    expect(texts, contains('01:15'));
    expect(texts, contains('Revisar esquema del núcleo'));
    expect(texts, contains('02:10'));

    final img = pg.layers.single.items.whereType<ImageItem>().single;
    expect(img.path, '/app/images/copia.png');
    expect(copied, ['/tmp/captura.png']);
    expect(img.width / img.height, closeTo(16 / 9, 0.01));
    expect(img.y + img.height / 2, lessThan(pg.height));
  });

  test('continúa en nuevas hojas cuando hay muchas notas y capturas', () async {
    final pages = await videoNotesToPages(
      title: 'Clase larga',
      apuntesText: [for (var i = 0; i < 35; i++) 'Apunte número $i'].join('\n'),
      entries: [
        for (var i = 0; i < 6; i++)
          VideoSheetEntry(atMs: i * 60000, imagePath: '/tmp/shot_$i.png'),
      ],
      measure: measure,
      imageSize: (_) async => const Size(1280, 720),
    );

    expect(pages.length, greaterThan(2));
    for (final pg in pages) {
      for (final item in pg.layers.single.items) {
        expect(item.y, lessThan(pg.height));
      }
    }
  });

  test('maneja capturas faltantes sin fallar', () async {
    final pages = await videoNotesToPages(
      title: 'Video',
      entries: const [VideoSheetEntry(atMs: 5000, imagePath: '/no/existe.png')],
      measure: measure,
      imageSize: (_) async => null,
    );

    final texts = pages.single.layers.single.items.whereType<TextItem>().map((t) => t.text).toList();
    expect(texts, contains('(Captura no disponible)'));
    expect(pages.single.layers.single.items.whereType<ImageItem>(), isEmpty);
  });
}
