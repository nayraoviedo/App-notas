import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../domain/drawing.dart';
import 'shape_recognizer.dart';

/// Qué hace el dedo/lápiz sobre la hoja.
/// - draw: dibujar con la herramienta elegida.
/// - eraseStrokes: borrar trazos completos.
/// - pan: mover la hoja.
/// - text: tocar la hoja para escribir; tocar un texto para editarlo.
/// - select: mover, agrandar y girar textos y fotos (collage).
enum InputMode { draw, eraseStrokes, pan, text, select }

/// Color, grosor, sensibilidad a la presión y estabilización recordados por
/// herramienta (como en las apps de notas).
class ToolSettings {
  const ToolSettings(this.color, this.size, {this.pressure, this.stabilization});
  final int color;
  final double size;

  /// 0–1. null = lo propio de la herramienta.
  final double? pressure;
  final double? stabilization;

  ToolSettings copyWith({int? color, double? size, double? pressure, double? stabilization}) =>
      ToolSettings(
        color ?? this.color,
        size ?? this.size,
        pressure: pressure ?? this.pressure,
        stabilization: stabilization ?? this.stabilization,
      );
}

/// Valores por defecto de presión y estabilización de cada herramienta
/// (los mismos que usa el dibujo, en `stroke_renderer.dart`).
(double, double) defaultFeel(ToolType t) => switch (t) {
      ToolType.pen => (0.15, 0.5),
      ToolType.fountain => (0.55, 0.5),
      ToolType.pencil => (0.35, 0.35),
      ToolType.brush => (0.8, 0.6),
      ToolType.marker => (0.3, 0.5),
      _ => (0.0, 0.5),
    };

/// Estado del lienzo: herramientas, capas, deshacer/rehacer y guardado.
class DrawingController extends ChangeNotifier {
  DrawingController(this._drawing, {this.onSave});

  Drawing _drawing;
  Drawing get drawing => _drawing;

  /// La tapa del cuaderno no se raya: ni trazos, ni textos, ni fotos.
  bool get readOnly => _drawing.paper.template == PaperTemplate.cover;

  /// La portada no se raya, pero si tiene trazos viejos (de antes de que
  /// fuera de solo lectura, o traídos de otra hoja) se pueden borrar.
  bool get coverHasMarks =>
      readOnly && _drawing.layers.any((l) => l.strokes.isNotEmpty);

  /// ¿Se permite borrar aquí? En la portada solo si queda algo que borrar.
  bool get _eraseBlocked => readOnly && !coverHasMarks;

  /// Se llama (con retraso) después de cada cambio, para guardar en disco.
  final Future<void> Function(Drawing)? onSave;
  Timer? _saveTimer;
  bool _dirty = false;

  /// Hay cambios sin guardar todavía.
  bool get isDirty => _dirty;

  // ------------------------------------------------------------ Herramientas

  ToolType tool = ToolType.pen;
  InputMode mode = InputMode.draw;

  /// Si está activo, solo el lápiz óptico dibuja y el dedo mueve la hoja.
  bool stylusOnly = false;

  final Map<ToolType, ToolSettings> _settings = {
    ToolType.pen: const ToolSettings(0xFF1F2328, 4),
    ToolType.fountain: const ToolSettings(0xFFB3261E, 5),
    ToolType.pencil: const ToolSettings(0xFF3A3A3A, 3),
    ToolType.brush: const ToolSettings(0xFF1677FF, 14),
    ToolType.marker: const ToolSettings(0xFFE5484D, 10),
    ToolType.highlighter: const ToolSettings(0xFFFFD60A, 26),
    ToolType.eraser: const ToolSettings(0xFFFFFFFF, 30),
    ToolType.tape: const ToolSettings(0xFFF6C6D2, 40),
  };

  ToolSettings get settings => _settings[tool]!;
  ToolSettings settingsFor(ToolType t) => _settings[t]!;

  void selectTool(ToolType t) {
    tool = t;
    mode = InputMode.draw;
    selectedItemId = null;
    selectedStrokes = {};
    selectedItems = {};
    lasso = null;
    notifyListeners();
  }

  void selectMode(InputMode m) {
    mode = m;
    if (m != InputMode.select) {
      selectedStrokes = {};
    selectedItems = {};
      lasso = null;
    }
    if (m != InputMode.select && m != InputMode.text) selectedItemId = null;
    notifyListeners();
  }

  void setColor(int color) {
    _settings[tool] = settings.copyWith(color: color);
    notifyListeners();
  }

  void setSize(double size) {
    _settings[tool] = settings.copyWith(size: size);
    notifyListeners();
  }

  void setFeel({double? pressure, double? stabilization}) {
    _settings[tool] = settings.copyWith(pressure: pressure, stabilization: stabilization);
    notifyListeners();
  }

  /// Colores rápidos de la barra (los últimos usados por herramienta).
  final Map<ToolType, List<int>> _recent = {};
  List<int> quickColors(ToolType t) {
    final defaults = t == ToolType.tape
        ? const [0xFFF6C6D2, 0xFFE9D7B5, 0xFFB9E2CF, 0xFFB8D3F0, 0xFFD9C8F2]
        : t == ToolType.highlighter
        ? const [0xFFFFE14D, 0xFFFFB27A, 0xFF8EF08E, 0xFFA8C8FF, 0xFFD7A8FF]
        : const [0xFF000000, 0xFFB3261E, 0xFF2F55C0, 0xFF0B7A55, 0xFFE0A000];
    return _recent[t] ?? defaults;
  }

  void setQuickColor(int slot, int color) {
    final list = [...quickColors(tool)];
    if (slot < 0 || slot >= list.length) return;
    list[slot] = color;
    _recent[tool] = list;
    setColor(color);
  }

  // ------------------------------------------------------------- Formas

  /// Estilo para las formas nuevas.
  int shapeColor = 0xFF000000;
  double shapeStrokeWidth = 4;
  bool shapeFill = false;

  void setShapeStyle({int? color, double? strokeWidth, bool? fill}) {
    shapeColor = color ?? shapeColor;
    shapeStrokeWidth = strokeWidth ?? shapeStrokeWidth;
    shapeFill = fill ?? shapeFill;
    notifyListeners();
  }

  void toggleStylusOnly() {
    stylusOnly = !stylusOnly;
    notifyListeners();
  }

  // ------------------------------------------------------------------ Capas

  int _active = 0;
  int get activeLayerIndex => _active.clamp(0, _drawing.layers.length - 1);
  DrawingLayer get activeLayer => _drawing.layers[activeLayerIndex];

  void setActiveLayer(int i) {
    _active = i;
    selectedStrokes = {};
    selectedItems = {};
    notifyListeners();
  }

  void addLayer() {
    _commit(() {
      final n = _drawing.layers.length + 1;
      final layer = DrawingLayer(
        id: '${DateTime.now().microsecondsSinceEpoch}',
        name: 'Capa $n',
      );
      final layers = [..._drawing.layers];
      layers.insert(activeLayerIndex + 1, layer); // encima de la activa
      _drawing = _drawing.copyWith(layers: layers);
      _active = activeLayerIndex + 1;
    });
  }

  void duplicateLayer(int i) {
    _commit(() {
      final src = _drawing.layers[i];
      final copy = DrawingLayer(
        id: '${DateTime.now().microsecondsSinceEpoch}',
        name: '${src.name} (copia)',
        opacity: src.opacity,
        strokes: [...src.strokes],
        items: [for (final it in src.items) _cloneItem(it)],
      );
      _drawing = _drawing.copyWith(layers: [..._drawing.layers]..insert(i + 1, copy));
      _active = i + 1;
    });
  }

  void deleteLayer(int i) {
    if (_drawing.layers.length <= 1) return; // siempre queda una
    _commit(() {
      _drawing = _drawing.copyWith(layers: [..._drawing.layers]..removeAt(i));
      if (_active >= _drawing.layers.length) _active = _drawing.layers.length - 1;
    });
  }

  /// Nuevo orden de capas, de abajo hacia arriba, por id.
  void reorderLayers(List<String> idsBottomToTop) {
    _commit(() {
      final byId = {for (final l in _drawing.layers) l.id: l};
      final activeId = activeLayer.id;
      final layers = [for (final id in idsBottomToTop) byId[id]!];
      _drawing = _drawing.copyWith(layers: layers);
      _active = layers.indexWhere((l) => l.id == activeId);
    });
  }

  void updateLayer(int i, DrawingLayer Function(DrawingLayer) change,
      {bool undoable = true}) {
    void apply() {
      final layers = [..._drawing.layers];
      layers[i] = change(layers[i]);
      _drawing = _drawing.copyWith(layers: layers);
    }

    if (undoable) {
      _commit(apply);
    } else {
      apply();
      _changed();
    }
  }

  void clearLayer(int i) =>
      updateLayer(i, (l) => l.copyWith(strokes: const [], items: const []));

  // ------------------------------------------------ Textos y fotos (collage)

  String? selectedItemId;

  static int _idCounter = 0;
  static String newItemId() =>
      '${DateTime.now().microsecondsSinceEpoch}-${_idCounter++}';

  CanvasItem _cloneItem(CanvasItem it) =>
      CanvasItem.fromJson({...it.toJson(), 'id': newItemId()})!;

  /// Capa y elemento con ese id (o null).
  (int, CanvasItem)? findItem(String? id) {
    if (id == null) return null;
    for (var i = 0; i < _drawing.layers.length; i++) {
      for (final it in _drawing.layers[i].items) {
        if (it.id == id) return (i, it);
      }
    }
    return null;
  }

  CanvasItem? get selectedItem => findItem(selectedItemId)?.$2;

  void selectItem(String? id) {
    selectedItemId = id;
    notifyListeners();
  }

  /// Agrega el elemento a la capa activa y lo deja seleccionado.
  void addItem(CanvasItem item) {
    if (!canDrawOnActiveLayer) return;
    _commit(() {
      final i = activeLayerIndex;
      final layers = [..._drawing.layers];
      layers[i] = layers[i].copyWith(items: [...layers[i].items, item]);
      _drawing = _drawing.copyWith(layers: layers);
      selectedItemId = item.id;
    });
  }

  /// Guarda un punto de "deshacer" antes de arrastrar/agrandar/girar, para
  /// que todo el gesto se deshaga de una vez.
  void beginItemChange() {
    _undo.add(_drawing);
    if (_undo.length > _maxHistory) _undo.removeAt(0);
    _redo.clear();
  }

  /// Deja elegido solo ese elemento, como si se hubiera tomado con el lazo
  /// (para llevarlo a otra hoja).
  void selectForMove(String id) {
    final found = findItem(id);
    if (found == null) return;
    _active = found.$1;
    selectedStrokes = {};
    selectedItems = {id};
    selectedItemId = null;
    notifyListeners();
  }

  /// Quita de esta hoja lo elegido con el lazo y lo devuelve (para llevarlo
  /// a otra hoja). Se puede deshacer.
  ///
  /// Con [afterDrag], va en el mismo paso de "deshacer" que el arrastre
  /// (que ya guardó uno con [beginItemChange]): así deshacer lo devuelve a
  /// donde estaba antes de arrastrarlo, no fuera del borde de la hoja.
  (List<Stroke>, List<CanvasItem>) takeSelection({bool afterDrag = false}) {
    if (!hasStrokeSelection || !canDrawOnActiveLayer) return (const [], const []);
    final strokes = [
      for (final k in selectedStrokes)
        if (k < activeLayer.strokes.length) activeLayer.strokes[k],
    ];
    final items = _selItems.toList();
    _removeSelection(undoable: !(afterDrag && canUndo));
    return (strokes, items);
  }

  /// Agrega trazos y elementos (traídos de otra hoja) a la capa activa, o a
  /// la primera que se pueda usar, y los deja elegidos con el lazo.
  void addContent(List<Stroke> strokes, List<CanvasItem> items) {
    if (readOnly || (strokes.isEmpty && items.isEmpty)) return;
    var li = activeLayerIndex;
    if (!canDrawOnActiveLayer) {
      li = _drawing.layers.indexWhere((l) => l.visible && !l.locked);
      if (li < 0) return;
      _active = li;
    }
    _commit(() {
      final layers = [..._drawing.layers];
      final start = layers[li].strokes.length;
      layers[li] = layers[li].copyWith(
        strokes: [...layers[li].strokes, ...strokes],
        items: [...layers[li].items, ...items],
      );
      _drawing = _drawing.copyWith(layers: layers);
      selectedStrokes = {for (var k = 0; k < strokes.length; k++) start + k};
      selectedItems = {for (final it in items) it.id};
    });
  }

  /// Copia de un trazo movido (para llevarlo a otra hoja).
  static Stroke shiftedStroke(Stroke s, Offset delta) => Stroke(
        tool: s.tool,
        color: s.color,
        size: s.size,
        thinning: s.thinning,
        streamline: s.streamline,
        points: [for (final p in s.points) StrokePoint(p.x + delta.dx, p.y + delta.dy, p.p)],
      );

  void updateItem(String id, CanvasItem Function(CanvasItem) change,
      {bool undoable = true}) {
    final found = findItem(id);
    if (found == null) return;
    final (li, _) = found;
    void apply() {
      final layers = [..._drawing.layers];
      layers[li] = layers[li].copyWith(
        items: [for (final it in layers[li].items) it.id == id ? change(it) : it],
      );
      _drawing = _drawing.copyWith(layers: layers);
    }

    if (undoable) {
      _commit(apply);
    } else {
      apply();
      _changed();
    }
  }

  void removeItem(String id) {
    final found = findItem(id);
    if (found == null) return;
    final (li, _) = found;
    _commit(() {
      final layers = [..._drawing.layers];
      layers[li] = layers[li].copyWith(
          items: layers[li].items.where((it) => it.id != id).toList());
      _drawing = _drawing.copyWith(layers: layers);
      if (selectedItemId == id) selectedItemId = null;
    });
  }

  void duplicateItem(String id) {
    if (readOnly) return;
    final it = findItem(id)?.$2;
    if (it == null) return;
    final copy = CanvasItem.fromJson({
      ...it.toJson(),
      'id': newItemId(),
      'x': it.x + 30,
      'y': it.y + 30,
    })!;
    final (li, _) = findItem(id)!;
    _commit(() {
      final layers = [..._drawing.layers];
      layers[li] = layers[li].copyWith(items: [...layers[li].items, copy]);
      _drawing = _drawing.copyWith(layers: layers);
      selectedItemId = copy.id;
    });
  }

  /// Pone el elemento encima (true) o debajo (false) de los demás de su capa.
  void reorderItem(String id, {required bool toFront}) {
    final found = findItem(id);
    if (found == null) return;
    final (li, item) = found;
    _commit(() {
      final layers = [..._drawing.layers];
      final rest = layers[li].items.where((it) => it.id != id).toList();
      layers[li] = layers[li].copyWith(items: toFront ? [...rest, item] : [item, ...rest]);
      _drawing = _drawing.copyWith(layers: layers);
    });
  }

  // ------------------------------------------------------------------- Hoja

  void setPaper(PaperStyle paper, {bool undoable = true}) {
    void apply() => _drawing = _drawing.copyWith(paper: paper);
    if (undoable) {
      _commit(apply);
    } else {
      apply();
      _changed();
    }
  }

  /// Pestaña al costado del cuaderno (null = quitar).
  void setTab(String? name, {int? color}) {
    _drawing = name == null || name.trim().isEmpty
        ? _drawing.copyWith(clearTab: true)
        : _drawing.copyWith(tab: name.trim(), tabColor: color);
    _changed();
  }

  void toggleBookmark() {
    _drawing = _drawing.copyWith(bookmarked: !_drawing.bookmarked);
    _changed();
  }

  /// Convierte la hoja en lienzo infinito (o la vuelve hoja normal A4).
  void setInfinite(bool on, {InfiniteGrow? grow}) {
    final g = grow ?? _drawing.grow;
    if (on == _drawing.infinite && g == _drawing.grow) return;
    _commit(() => _drawing = on
        ? _drawing.copyWith(
            infinite: true,
            grow: g,
            // Vertical: ancho de hoja y largo que crece; horizontal: al revés.
            width: g == InfiniteGrow.down ? Drawing.a4Width : math.max(_drawing.width, Drawing.infiniteStart),
            height: g == InfiniteGrow.right ? Drawing.a4Width : math.max(_drawing.height, Drawing.infiniteStart),
          )
        : _drawing.copyWith(infinite: false, width: Drawing.a4Width, height: Drawing.a4Height));
  }

  /// En el lienzo infinito, agranda la hoja si se dibuja cerca del borde.
  void _growInfinite() {
    if (!_drawing.infinite) return;
    var maxX = 0.0, maxY = 0.0;
    for (final l in _drawing.layers) {
      for (final s in l.strokes) {
        final b = s.bounds;
        if (b.right > maxX) maxX = b.right;
        if (b.bottom > maxY) maxY = b.bottom;
      }
      for (final it in l.items) {
        if (it.x + 400 > maxX) maxX = it.x + 400;
        if (it.y + 400 > maxY) maxY = it.y + 400;
      }
    }
    final g = _drawing.grow;
    final w = g != InfiniteGrow.down && maxX > _drawing.width - 800 ? maxX + 1600 : _drawing.width;
    final h = g != InfiniteGrow.right && maxY > _drawing.height - 800 ? maxY + 1600 : _drawing.height;
    if (w != _drawing.width || h != _drawing.height) {
      _drawing = _drawing.copyWith(width: w, height: h);
    }
  }

  void setLandscape(bool landscape) {
    if (landscape == _drawing.isLandscape) return;
    _commit(() => _drawing =
        _drawing.copyWith(width: _drawing.height, height: _drawing.width));
  }

  // ----------------------------------------------------------------- Trazos

  Stroke? currentStroke;

  bool get canDrawOnActiveLayer => !readOnly && activeLayer.visible && !activeLayer.locked;

  /// True si el trazo actual ya se convirtió en figura (se ignoran más puntos).
  bool _snapped = false;

  /// [sizeScale] < 1 hace el trazo más fino (por ejemplo, con zoom alto).
  void startStroke(Offset at, double? pressure, {double sizeScale = 1}) {
    if (tool == ToolType.eraser ? _eraseBlocked : !canDrawOnActiveLayer) return;
    _snapped = false;
    if (tool == ToolType.eraser) {
      // Borrador por área: corta los trazos justo donde pasa (no pinta
      // "transparente", así solo borra lo que toca).
      _erasingGesture = false;
      _eraserRadius = (settings.size * sizeScale).clamp(2, 120) / 2;
      eraserAt = at;
      _eraseArea(at, at);
      notifyListeners();
      return;
    }
    currentStroke = Stroke(
      tool: tool,
      color: settings.color,
      size: (settings.size * sizeScale).clamp(0.5, 120),
      thinning: settings.pressure,
      streamline: settings.stabilization,
      points: [StrokePoint(at.dx, at.dy, pressure)],
    );
    notifyListeners();
  }

  void extendStroke(Offset at, double? pressure) {
    final prev = eraserAt;
    if (prev != null) {
      if ((prev - at).distanceSquared < 0.8) return;
      eraserAt = at;
      _eraseArea(prev, at);
      notifyListeners();
      return;
    }
    final s = currentStroke;
    if (s == null || _snapped) return;
    final last = s.points.last;
    // Ignorar movimientos mínimos (menos puntos = archivo más liviano).
    if ((Offset(last.x, last.y) - at).distanceSquared < 0.8) return;
    s.points.add(StrokePoint(at.dx, at.dy, pressure));
    notifyListeners();
  }

  void endStroke() {
    if (eraserAt != null) {
      eraserAt = null;
      _erasingGesture = false;
      notifyListeners();
      return;
    }
    final s = currentStroke;
    if (s == null) return;
    currentStroke = null;
    _commit(() {
      final i = activeLayerIndex;
      final layers = [..._drawing.layers];
      layers[i] = layers[i].copyWith(strokes: [...layers[i].strokes, s]);
      _drawing = _drawing.copyWith(layers: layers);
    });
  }

  /// "Ajuste de figura": si el trazo actual parece una figura, lo reemplaza
  /// por la figura perfecta. Devuelve la figura reconocida (o null).
  RecognizedShape? snapCurrentStroke() {
    final s = currentStroke;
    if (s == null || _snapped) return null;
    if (s.tool == ToolType.eraser || s.tool == ToolType.highlighter || s.tool == ToolType.tape) {
      return null;
    }
    final r = ShapeRecognizer.recognize(s.points);
    if (r == null) return null;
    _snapped = true;
    currentStroke = Stroke(
      tool: s.tool,
      color: s.color,
      size: s.size,
      thinning: s.thinning,
      streamline: s.streamline,
      points: r.$2,
    );
    notifyListeners();
    return r.$1;
  }

  /// Cancela el trazo (por ejemplo, al poner un segundo dedo para hacer zoom).
  void cancelStroke() {
    if (eraserAt != null) {
      eraserAt = null;
      _erasingGesture = false;
      notifyListeners();
      return;
    }
    if (currentStroke == null) return;
    currentStroke = null;
    notifyListeners();
  }

  // ----------------------------------------------- Lazo (seleccionar trazos)

  /// Línea del lazo mientras se dibuja (null = no hay).
  List<Offset>? lasso;

  /// Trazos seleccionados (índices en la capa activa).
  Set<int> selectedStrokes = {};

  /// Textos, fotos, stickers y figuras de la capa activa elegidos con el lazo.
  Set<String> selectedItems = {};

  /// Tamaño de un elemento (sin escala). La pantalla pone uno exacto para
  /// los textos; este es aproximado.
  static Size Function(CanvasItem) itemSizer = roughItemSize;

  static Size roughItemSize(CanvasItem it) => switch (it) {
        TextItem t => Size(t.width, t.size * 1.4 * (1 + '\n'.allMatches(t.text).length)),
        ImageItem i => Size(i.width, i.height),
        StickerItem st => Size(st.width, st.height),
        ShapeItem sh => Size(sh.width + sh.strokeWidth + 12, sh.height + sh.strokeWidth + 12),
      };

  /// Rectángulo que ocupa un elemento en la hoja (aprox. si está girado).
  static Rect itemRect(CanvasItem it) {
    final sz = itemSizer(it) * it.scale;
    final rot = it.rotation % math.pi;
    final w = sz.width * math.cos(rot).abs() + sz.height * math.sin(rot).abs();
    final h = sz.width * math.sin(rot).abs() + sz.height * math.cos(rot).abs();
    return Rect.fromCenter(center: Offset(it.x, it.y), width: w, height: h);
  }

  Iterable<CanvasItem> get _selItems =>
      activeLayer.items.where((it) => selectedItems.contains(it.id));

  bool get hasStrokeSelection => selectedStrokes.isNotEmpty || selectedItems.isNotEmpty;

  Rect? get selectionBounds {
    if (!hasStrokeSelection) return null;
    final strokes = activeLayer.strokes;
    Rect? r;
    for (final i in selectedStrokes) {
      if (i >= strokes.length) continue;
      final b = strokes[i].bounds;
      r = r == null ? b : r.expandToInclude(b);
    }
    for (final it in _selItems) {
      final b = itemRect(it);
      r = r == null ? b : r.expandToInclude(b);
    }
    return r;
  }

  void beginLasso(Offset at) {
    if (!canDrawOnActiveLayer) return;
    lasso = [at];
    selectedStrokes = {};
    selectedItems = {};
    notifyListeners();
  }

  void extendLasso(Offset at) {
    final l = lasso;
    if (l == null) return;
    if ((l.last - at).distanceSquared < 9) return;
    l.add(at);
    notifyListeners();
  }

  void cancelLasso() {
    lasso = null;
    notifyListeners();
  }

  /// Selecciona los trazos de la capa activa que quedan dentro del lazo
  /// (al menos el 60 % de sus puntos).
  void endLasso() {
    final l = lasso;
    lasso = null;
    // Una capa con candado u oculta no se toca: ni sus trazos ni lo demás.
    if (l == null || l.length < 3 || !canDrawOnActiveLayer) {
      selectedStrokes = {};
      selectedItems = {};
      notifyListeners();
      return;
    }
    final poly = Path()..addPolygon(l, true);
    final sel = <int>{};
    final strokes = activeLayer.strokes;
    for (var i = 0; i < strokes.length; i++) {
      final pts = strokes[i].points;
      if (pts.isEmpty) continue;
      final inside = pts.where((p) => poly.contains(Offset(p.x, p.y))).length;
      if (inside >= pts.length * 0.6) sel.add(i);
    }
    selectedStrokes = sel;
    // Y los textos, fotos, stickers y figuras cuyo centro queda adentro.
    selectedItems = {
        for (final it in activeLayer.items)
          if (poly.contains(Offset(it.x, it.y))) it.id,
    };
    notifyListeners();
  }

  void clearStrokeSelection() {
    if (!hasStrokeSelection && lasso == null) return;
    selectedStrokes = {};
    selectedItems = {};
    lasso = null;
    notifyListeners();
  }

  /// Quita cualquier selección (del lazo o de un objeto suelto).
  void clearSelection() {
    if (!hasStrokeSelection && lasso == null && selectedItemId == null) return;
    selectedStrokes = {};
    selectedItems = {};
    lasso = null;
    selectedItemId = null;
    notifyListeners();
  }

  /// Selecciona todos los trazos y objetos de la capa activa.
  bool selectAll() {
    if (!canDrawOnActiveLayer) return false;
    final layer = activeLayer;
    if (layer.strokes.isEmpty && layer.items.isEmpty) return false;
    mode = InputMode.select;
    lasso = null;
    selectedItemId = null;
    selectedStrokes = {for (var k = 0; k < layer.strokes.length; k++) k};
    selectedItems = {for (final it in layer.items) it.id};
    notifyListeners();
    return true;
  }

  static List<Stroke> _clipStrokes = const [];
  static List<CanvasItem> _clipItems = const [];
  static int _pasteCount = 0;

  static bool get hasClipboard => _clipStrokes.isNotEmpty || _clipItems.isNotEmpty;

  @visibleForTesting
  static void clearClipboard() {
    _clipStrokes = const [];
    _clipItems = const [];
    _pasteCount = 0;
  }

  bool _canEditItemLayer(String id) {
    final found = findItem(id);
    if (found == null || readOnly) return false;
    final layer = _drawing.layers[found.$1];
    return layer.visible && !layer.locked;
  }

  /// Copia al portapapeles de la hoja lo seleccionado (lazo u objeto suelto).
  bool copySelection() {
    if (hasStrokeSelection) {
      final strokes = [
        for (final k in selectedStrokes)
          if (k < activeLayer.strokes.length) _copyStroke(activeLayer.strokes[k]),
      ];
      final items = [for (final it in _selItems) _cloneItem(it)];
      if (strokes.isEmpty && items.isEmpty) return false;
      _clipStrokes = strokes;
      _clipItems = items;
      _pasteCount = 0;
      return true;
    }
    final id = selectedItemId;
    final item = findItem(id)?.$2;
    if (item == null) return false;
    _clipStrokes = const [];
    _clipItems = [_cloneItem(item)];
    _pasteCount = 0;
    return true;
  }

  /// Corta lo seleccionado (copia y borra en un paso deshacible).
  bool cutSelection() {
    if (hasStrokeSelection) {
      if (!canDrawOnActiveLayer) return false;
    } else if (selectedItemId != null) {
      if (!_canEditItemLayer(selectedItemId!)) return false;
    } else {
      return false;
    }
    if (!copySelection()) return false;
    return deleteAnySelection();
  }

  /// Pega en la hoja lo copiado o cortado (con un pequeño desplazamiento).
  bool paste() {
    if (!hasClipboard || readOnly) return false;
    var li = activeLayerIndex;
    if (!canDrawOnActiveLayer) {
      li = _drawing.layers.indexWhere((l) => l.visible && !l.locked);
      if (li < 0) return false;
    }
    _pasteCount++;
    final step = 24.0 * _pasteCount;
    var delta = Offset(step, step);
    if (!_drawing.infinite) {
      Rect? r;
      for (final s in _clipStrokes) {
        final b = s.bounds.shift(delta);
        r = r == null ? b : r.expandToInclude(b);
      }
      for (final it in _clipItems) {
        final b = itemRect(it).shift(delta);
        r = r == null ? b : r.expandToInclude(b);
      }
      if (r != null) {
        double fit(double lo, double hi, double max) {
          if (hi - lo >= max) return -lo + (max - (hi - lo)) / 2;
          if (lo < 0) return -lo;
          if (hi > max) return max - hi;
          return 0;
        }
        delta += Offset(fit(r.left, r.right, _drawing.width), fit(r.top, r.bottom, _drawing.height));
      }
    }
    final strokes = [for (final s in _clipStrokes) _copyStroke(s, delta: delta)];
    final items = [
      for (final it in _clipItems) _cloneItem(it).moved(x: it.x + delta.dx, y: it.y + delta.dy),
    ];
    if (strokes.isEmpty && items.isEmpty) return false;
    _commit(() {
      _active = li;
      mode = InputMode.select;
      lasso = null;
      final layers = [..._drawing.layers];
      final start = layers[li].strokes.length;
      layers[li] = layers[li].copyWith(
        strokes: [...layers[li].strokes, ...strokes],
        items: [...layers[li].items, ...items],
      );
      _drawing = _drawing.copyWith(layers: layers);
      if (strokes.isEmpty && items.length == 1) {
        selectedStrokes = {};
        selectedItems = {};
        selectedItemId = items.single.id;
      } else {
        selectedItemId = null;
        selectedStrokes = {for (var k = 0; k < strokes.length; k++) start + k};
        selectedItems = {for (final it in items) it.id};
      }
    });
    return true;
  }

  Stroke _copyStroke(Stroke s, {Offset delta = Offset.zero, int? color}) => Stroke(
        tool: s.tool,
        color: color ?? s.color,
        size: s.size,
        thinning: s.thinning,
        streamline: s.streamline,
        points: [for (final p in s.points) StrokePoint(p.x + delta.dx, p.y + delta.dy, p.p)],
      );

  void _changeSelected(Stroke Function(Stroke) f,
      {bool undoable = true, CanvasItem Function(CanvasItem)? items}) {
    if (!hasStrokeSelection || !canDrawOnActiveLayer) return;
    void apply() {
      final i = activeLayerIndex;
      final layers = [..._drawing.layers];
      final strokes = [...layers[i].strokes];
      for (final k in selectedStrokes) {
        if (k < strokes.length) strokes[k] = f(strokes[k]);
      }
      final its = items == null
          ? layers[i].items
          : [
              for (final it in layers[i].items) selectedItems.contains(it.id) ? items(it) : it,
            ];
      layers[i] = layers[i].copyWith(strokes: strokes, items: its);
      _drawing = _drawing.copyWith(layers: layers);
    }

    if (undoable) {
      _commit(apply);
    } else {
      apply();
      _changed();
    }
  }

  /// Mover los trazos seleccionados (llamar antes a [beginItemChange]).
  void moveSelection(Offset delta) => _changeSelected(
        (s) => _copyStroke(s, delta: delta),
        undoable: false,
        items: (it) => it.moved(x: it.x + delta.dx, y: it.y + delta.dy),
      );

  void recolorSelection(int color) => _changeSelected(
        (s) => _copyStroke(s, color: color),
        items: (it) => switch (it) {
          // Pintar el objeto completo quita los colores por tramo.
          TextItem t => t.copyWith(
              color: color,
              runs: t.runs
                  .map((r) => r.withoutColor())
                  .where((r) => r.hasOverrides)
                  .toList(growable: false),
            ),
          ShapeItem sh => sh.copyWith(color: color),
          _ => it,
        },
      );

  void deleteSelection() => _removeSelection(undoable: true);

  /// Borra lo que esté seleccionado: lazo (trazos/objetos) o un objeto suelto.
  bool deleteAnySelection() {
    if (hasStrokeSelection) {
      if (!canDrawOnActiveLayer) return false;
      _removeSelection(undoable: true);
      return true;
    }
    final id = selectedItemId;
    if (id == null || !_canEditItemLayer(id)) return false;
    removeItem(id);
    return true;
  }

  void _removeSelection({required bool undoable}) {
    if (!hasStrokeSelection || !canDrawOnActiveLayer) return;
    void apply() {
      final i = activeLayerIndex;
      final layers = [..._drawing.layers];
      final keep = <Stroke>[
        for (var k = 0; k < layers[i].strokes.length; k++)
          if (!selectedStrokes.contains(k)) layers[i].strokes[k],
      ];
      final keepItems = [
        for (final it in layers[i].items)
          if (!selectedItems.contains(it.id)) it,
      ];
      layers[i] = layers[i].copyWith(strokes: keep, items: keepItems);
      _drawing = _drawing.copyWith(layers: layers);
      selectedStrokes = {};
      selectedItems = {};
    }

    if (undoable) {
      _commit(apply);
    } else {
      apply();
      _changed();
    }
  }

  /// Duplica lo que esté seleccionado: lazo o un objeto suelto.
  void duplicateAnySelection() {
    if (hasStrokeSelection) {
      duplicateSelection();
      return;
    }
    final id = selectedItemId;
    if (id == null || !_canEditItemLayer(id)) return;
    duplicateItem(id);
  }

  void duplicateSelection() {
    if (!canDrawOnActiveLayer || !hasStrokeSelection) return;
    _commit(() {
      final i = activeLayerIndex;
      final layers = [..._drawing.layers];
      final strokes = [...layers[i].strokes];
      final copies = [
        for (final k in selectedStrokes)
          if (k < strokes.length) _copyStroke(strokes[k], delta: const Offset(30, 30)),
      ];
      final start = strokes.length;
      strokes.addAll(copies);
      final itemCopies = [
        for (final it in layers[i].items)
          if (selectedItems.contains(it.id))
            _cloneItem(it).moved(x: it.x + 30, y: it.y + 30),
      ];
      layers[i] = layers[i].copyWith(strokes: strokes, items: [...layers[i].items, ...itemCopies]);
      _drawing = _drawing.copyWith(layers: layers);
      selectedStrokes = {for (var k = 0; k < copies.length; k++) start + k};
      selectedItems = {for (final it in itemCopies) it.id};
    });
  }

  // ------------------------------------------------- Borrar trazos completos

  bool _erasingGesture = false;

  void beginEraseStrokes() => _erasingGesture = false;

  /// Dónde está el borrador por área mientras se arrastra (para dibujar el
  /// círculo); null si no se está borrando.
  Offset? eraserAt;
  double _eraserRadius = 15;
  double get eraserRadius => _eraserRadius;

  /// Borra la parte de los trazos que queda dentro del recorrido a→b, en
  /// todas las capas visibles y sin candado (no solo la activa: si no, un
  /// trazo de otra capa "no se deja borrar").
  void _eraseArea(Offset a, Offset b) {
    if (_eraseBlocked) return;
    final r = _eraserRadius;
    final hit = Rect.fromPoints(a, b).inflate(r);
    var changed = false;
    final layers = [..._drawing.layers];
    for (var li = 0; li < layers.length; li++) {
      final layer = layers[li];
      if (!layer.visible || layer.locked) continue;
      var layerChanged = false;
      final out = <Stroke>[];
      for (final s in layer.strokes) {
        if (!s.bounds.overlaps(hit)) {
          out.add(s);
          continue;
        }
        final cut = _cutStroke(s, a, b, r);
        if (cut == null) {
          out.add(s);
        } else {
          layerChanged = true;
          out.addAll(cut);
        }
      }
      if (layerChanged) {
        changed = true;
        layers[li] = layer.copyWith(strokes: out);
      }
    }
    if (!changed) return;
    void apply() => _drawing = _drawing.copyWith(layers: layers);

    // Un solo paso de "deshacer" por pasada del borrador.
    if (!_erasingGesture) {
      _erasingGesture = true;
      _commit(apply);
    } else {
      apply();
      _changed();
    }
  }

  /// Los pedazos que quedan de [s] después de borrar el recorrido a→b con
  /// radio [r]; null si no lo toca.
  static List<Stroke>? _cutStroke(Stroke s, Offset a, Offset b, double r) {
    final reach = r + s.size * 0.35;
    bool inside(double x, double y) => _distToSegment(Offset(x, y), a, b) <= reach;
    // La cinta y los trazos de un punto se borran enteros si se tocan.
    if (s.tool == ToolType.tape || s.points.length < 2) {
      return s.points.any((p) => inside(p.x, p.y)) || _hits(s, a, reach) ? const [] : null;
    }
    // Puntos más juntos para poder cortar en cualquier parte (las líneas
    // rectas tienen solo dos puntos).
    final step = (reach / 3).clamp(1.0, 6.0);
    final pts = <StrokePoint>[s.points.first];
    for (var i = 1; i < s.points.length; i++) {
      final p0 = s.points[i - 1], p1 = s.points[i];
      final d = (Offset(p1.x, p1.y) - Offset(p0.x, p0.y)).distance;
      final n = (d / step).floor();
      for (var k = 1; k < n; k++) {
        final t = k / n;
        final pr = p0.p == null || p1.p == null ? p1.p : p0.p! + (p1.p! - p0.p!) * t;
        pts.add(StrokePoint(p0.x + (p1.x - p0.x) * t, p0.y + (p1.y - p0.y) * t, pr));
      }
      pts.add(p1);
    }
    final flags = [for (final p in pts) inside(p.x, p.y)];
    if (!flags.contains(true)) return null;
    final pieces = <Stroke>[];
    var run = <StrokePoint>[];
    void close() {
      if (run.length >= 2) {
        pieces.add(Stroke(
          tool: s.tool,
          color: s.color,
          size: s.size,
          thinning: s.thinning,
          streamline: s.streamline,
          points: run,
        ));
      }
      run = <StrokePoint>[];
    }

    for (var i = 0; i < pts.length; i++) {
      if (flags[i]) {
        close();
      } else {
        run.add(pts[i]);
      }
    }
    close();
    return pieces;
  }

  /// Borra los trazos enteros que pasen cerca de [at] (en todas las capas
  /// visibles y sin candado).
  void eraseStrokesAt(Offset at, {double radius = 14}) {
    if (_eraseBlocked) return;
    var changed = false;
    final layers = [..._drawing.layers];
    for (var li = 0; li < layers.length; li++) {
      final layer = layers[li];
      if (!layer.visible || layer.locked) continue;
      final keep = layer.strokes.where((s) => !_hits(s, at, radius)).toList();
      if (keep.length == layer.strokes.length) continue;
      changed = true;
      layers[li] = layer.copyWith(strokes: keep);
    }
    if (!changed) return;
    void apply() => _drawing = _drawing.copyWith(layers: layers);

    // Un solo paso de "deshacer" por gesto, aunque borre varios trazos.
    if (!_erasingGesture) {
      _erasingGesture = true;
      _commit(apply);
    } else {
      apply();
      _changed();
    }
  }

  static bool _hits(Stroke s, Offset at, double radius) {
    if (!s.bounds.inflate(radius).contains(at)) return false;
    final r = radius + s.size / 2;
    final r2 = r * r;
    for (var i = 0; i < s.points.length; i++) {
      final a = Offset(s.points[i].x, s.points[i].y);
      if ((a - at).distanceSquared <= r2) return true;
      if (i + 1 < s.points.length) {
        final b = Offset(s.points[i + 1].x, s.points[i + 1].y);
        if (_distToSegment(at, a, b) <= r) return true;
      }
    }
    return false;
  }

  static double _distToSegment(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.distanceSquared;
    if (len2 == 0) return (p - a).distance;
    final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  // ------------------------------------------------------ Deshacer / Rehacer

  final List<Drawing> _undo = [];
  final List<Drawing> _redo = [];
  static const _maxHistory = 300;

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  /// Las capas y listas de trazos son inmutables, así que guardar una "foto"
  /// del dibujo anterior es barato (solo referencias).
  void _commit(VoidCallback change) {
    _undo.add(_drawing);
    if (_undo.length > _maxHistory) _undo.removeAt(0);
    _redo.clear();
    change();
    _changed();
  }

  /// Historial para no perderlo al pasar a otra hoja y volver.
  (List<Drawing>, List<Drawing>, Drawing) get history => (List.of(_undo), List.of(_redo), _drawing);

  /// Recupera el historial si la hoja no cambió desde que se guardó.
  void restoreHistory((List<Drawing>, List<Drawing>, Drawing) h) {
    final (u, r, at) = h;
    if (jsonEncode(at.toJson()) != jsonEncode(_drawing.toJson())) return;
    _undo
      ..clear()
      ..addAll(u);
    _redo
      ..clear()
      ..addAll(r);
    _drawing = at; // mismas referencias que el historial
    notifyListeners();
  }

  void undo() {
    if (!canUndo) return;
    _redo.add(_drawing);
    _drawing = _undo.removeLast();
    selectedStrokes = {};
    selectedItems = {};
    if (findItem(selectedItemId) == null) selectedItemId = null;
    _changed();
  }

  void redo() {
    if (!canRedo) return;
    _undo.add(_drawing);
    _drawing = _redo.removeLast();
    selectedStrokes = {};
    selectedItems = {};
    if (findItem(selectedItemId) == null) selectedItemId = null;
    _changed();
  }

  // ---------------------------------------------------------------- Guardar

  void _changed() {
    _growInfinite();
    _dirty = true;
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), flush);
  }

  Future<void> flush() async {
    _saveTimer?.cancel();
    if (!_dirty || onSave == null) return;
    _dirty = false;
    await onSave!(_drawing);
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    super.dispose();
  }

  /// Presión normalizada de un evento de puntero (null = simular).
  static double? normalizePressure(
      {required bool isStylus, required double pressure, required double min, required double max}) {
    if (!isStylus || max <= min) return null;
    return ((pressure - min) / (max - min)).clamp(0.05, 1.0);
  }

  static double clampSize(double v) => math.max(1, math.min(80, v));
}
