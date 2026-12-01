import 'dart:math' as math;
import 'dart:ui';

import '../../../core/utils/time_format.dart';
import '../../drawing/domain/drawing.dart';

/// Un elemento de "Notas y capturas" de un video para pasarlo a una hoja.
class VideoSheetEntry {
  const VideoSheetEntry({required this.atMs, this.text, this.imagePath});

  final int atMs;
  final String? text;
  final String? imagePath;
}

/// Convierte lo apuntado en un video (Apuntes y Notas/capturas) en una o más
/// hojas rayadas (A4) para dibujar, subrayar o editar encima.
Future<List<Drawing>> videoNotesToPages({
  required String title,
  String? apuntesText,
  List<VideoSheetEntry> entries = const [],
  required Size Function(TextItem) measure,
  required Future<Size?> Function(String path) imageSize,
  Future<String> Function(String path)? copyImage,
}) async {
  const w = Drawing.a4Width, h = Drawing.a4Height;
  const s = 40.0; // renglón de PaperTemplate.lined
  const top = s * 2.5;
  const firstY = top - s * 0.85;
  const left = s * 2 + 12; // después del margen rojo
  const width = w - left - 30;
  const maxY = h - s;
  const maxImgHeight = 480.0;

  var seq = 0;
  String nextId() => 'vid-${DateTime.now().microsecondsSinceEpoch}-${seq++}';

  TextItem makeText(
    String t, {
    double size = 27,
    int color = 0xFF2B2B2B,
    bool bold = false,
  }) =>
      TextItem(
        id: nextId(),
        x: 0,
        y: 0,
        text: t,
        font: 'Patrick Hand',
        size: size,
        color: color,
        bold: bold,
        width: width,
        lineHeight: s / size,
      );

  TextItem placeText(TextItem t, double y) {
    final sz = measure(t);
    return t.copyWith(x: left + sz.width / 2, y: y + sz.height / 2);
  }

  double snap(double height) => (height / s).ceil().clamp(1, 999) * s;

  final pages = <List<CanvasItem>>[];
  var items = <CanvasItem>[];
  var y = firstY;

  void newPage() {
    pages.add(items);
    items = [];
    y = firstY;
  }

  void addWrappedText(
    String body, {
    double size = 27,
    int color = 0xFF2B2B2B,
    bool bold = false,
    double afterGap = 0,
  }) {
    final full = makeText(body, size: size, color: color, bold: bold);
    final bh = measure(full).height;
    if (y + bh <= maxY) {
      items.add(placeText(full, y));
      y += snap(bh) + afterGap;
      return;
    }
    if (y > firstY && bh <= maxY - firstY) {
      newPage();
      items.add(placeText(full, y));
      y += snap(bh) + afterGap;
      return;
    }
    final words = body.split(' ');
    var buf = <String>[];
    for (final word in words) {
      final candidate = makeText([...buf, word].join(' '), size: size, color: color, bold: bold);
      if (y + measure(candidate).height > maxY && buf.isNotEmpty) {
        final piece = makeText(buf.join(' '), size: size, color: color, bold: bold);
        items.add(placeText(piece, y));
        newPage();
        buf = [word];
      } else {
        buf.add(word);
      }
    }
    if (buf.isNotEmpty) {
      final piece = makeText(buf.join(' '), size: size, color: color, bold: bold);
      final ph = measure(piece).height;
      if (y + ph > maxY && y > firstY) newPage();
      items.add(placeText(piece, y));
      y += snap(ph) + afterGap;
    }
  }

  items.add(placeText(makeText(title, size: 30, bold: true, color: 0xFF8A3B22), y - s));

  final hasApuntes = apuntesText != null && apuntesText.trim().isNotEmpty;
  final hasEntries = entries.isNotEmpty;

  if (hasApuntes) {
    if (hasEntries) {
      addWrappedText('Apuntes', size: 28, bold: true, color: 0xFF8A3B22);
    }
    final lines = apuntesText.replaceAll('\r\n', '\n').split('\n');
    for (final raw in lines) {
      final line = raw.trimRight();
      if (line.trim().isEmpty) {
        if (y > firstY) y = math.min(maxY, y + s);
        continue;
      }
      addWrappedText(line);
    }
  }

  if (hasEntries) {
    if (hasApuntes) {
      if (y + s * 4 > maxY) {
        newPage();
      } else {
        y += s;
      }
      addWrappedText('Notas y capturas', size: 28, bold: true, color: 0xFF8A3B22);
    }
    for (final entry in entries) {
      final head = makeText(formatMs(entry.atMs), size: 22, color: 0xFF1677FF);
      final headRows = snap(measure(head).height);

      final imgPath = entry.imagePath;
      if (imgPath != null) {
        final rawSize = await imageSize(imgPath);
        if (rawSize != null && rawSize.width > 0 && rawSize.height > 0) {
          final k = math.min(width / rawSize.width, maxImgHeight / rawSize.height);
          final imgW = rawSize.width * k;
          final imgH = rawSize.height * k;
          if (y + headRows + imgH > maxY && y > firstY) newPage();
          items.add(placeText(head, y));
          y += headRows;
          final storedPath = copyImage == null ? imgPath : await copyImage(imgPath);
          items.add(ImageItem(
            id: nextId(),
            x: left + imgW / 2,
            y: y + imgH / 2,
            path: storedPath,
            width: imgW,
            height: imgH,
          ));
          y += ((imgH / s).ceil() + 1) * s;
        } else {
          if (y + headRows + s > maxY && y > firstY) newPage();
          items.add(placeText(head, y));
          y += headRows;
          addWrappedText('(Captura no disponible)', color: 0xFF6E7781, afterGap: s);
        }
        continue;
      }

      final text = entry.text?.trim() ?? '';
      if (text.isEmpty) continue;
      final bh = measure(makeText(text)).height;
      if (y + headRows + bh > maxY && y > firstY) newPage();
      items.add(placeText(head, y));
      y += headRows;
      addWrappedText(text, afterGap: s);
    }
  }

  pages.add(items);
  return [
    for (final pageItems in pages)
      Drawing(
        width: w,
        height: h,
        paper: const PaperStyle(template: PaperTemplate.lined),
        layers: [DrawingLayer(id: 'l1', name: 'Capa 1', items: pageItems)],
      ),
  ];
}
