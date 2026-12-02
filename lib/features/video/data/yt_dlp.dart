import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../transcription/domain/transcript_segment.dart';

/// Pista de subtítulos de YouTube disponible para mostrar o transcribir.
class YtSubtitle {
  const YtSubtitle({
    required this.lang,
    required this.label,
    required this.url,
    this.auto = false,
  });

  final String lang;
  final String label;
  final String url;
  final bool auto;
}

/// Enlace directo de un video de YouTube para el reproductor propio.
typedef YtStream = ({
  String url,
  Map<String, String> headers,
  String? audioUrl,
  List<int> heights,
  List<YtSubtitle> subtitles,
});

/// En la compu no hay reproductor de YouTube incrustado: se usa yt-dlp
/// (programa libre) para obtener el enlace directo del video y se reproduce
/// con el reproductor propio de Kumo. La primera vez Kumo lo baja solo a su
/// carpeta; no hay que instalar nada.
///
/// Desde fines de 2025 yt-dlp necesita un motor de JavaScript (Deno) para
/// abrir videos de YouTube; sin él, YouTube no entrega el video. Kumo también
/// lo baja solo (~40 MB, solo la primera vez).
class YtDlp {
  static const _release = 'https://github.com/yt-dlp/yt-dlp/releases/latest/download';
  static const _denoRelease = 'https://github.com/denoland/deno/releases/latest/download';

  static Future<Directory> _dir() async {
    final dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'kumo-tools'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  static String get _asset => Platform.isWindows
      ? 'yt-dlp.exe'
      : Platform.isMacOS
          ? 'yt-dlp_macos'
          : 'yt-dlp_linux';

  static bool _old(File f, int days) =>
      f.existsSync() && DateTime.now().difference(f.lastModifiedSync()).inDays > days;

  static Future<bool> _download(String url, File dest) async {
    try {
      final res = await http.get(Uri.parse(url));
      if (res.statusCode != 200) return false;
      final tmp = File('${dest.path}.tmp');
      await tmp.writeAsBytes(res.bodyBytes, flush: true);
      if (dest.existsSync()) await dest.delete();
      await tmp.rename(dest.path);
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _runs(String exe, List<String> args) async {
    try {
      final r = await Process.run(exe, args).timeout(const Duration(seconds: 30));
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Cómo llamar a yt-dlp: el programa listo para usar o, si este no abre
  /// en la compu (procesadores antiguos), la versión para Python.
  static List<String>? _cmd;

  static Future<List<String>> _ensure(void Function(String)? onStatus) async {
    final dir = await _dir();
    final bin = File(p.join(dir.path, Platform.isWindows ? 'yt-dlp.exe' : 'yt-dlp'));
    if (!bin.existsSync() || _old(bin, 21)) {
      onStatus?.call('Preparando el reproductor de YouTube (solo la primera vez)…');
      if (await _download('$_release/$_asset', bin)) {
        _cmd = null;
        if (!Platform.isWindows) await Process.run('chmod', ['+x', bin.path]);
      } else if (!bin.existsSync()) {
        throw Exception('No se pudo bajar el ayudante de YouTube. ¿Hay internet?');
      }
    }
    if (_cmd != null) return _cmd!;
    if (await _runs(bin.path, ['--version'])) return _cmd = [bin.path];
    if (Platform.isWindows) throw Exception('El ayudante de YouTube no abre en esta compu.');

    // Plan B: la versión para Python (Ubuntu ya trae python3).
    final pyz = File(p.join(dir.path, 'yt-dlp.pyz'));
    if (!pyz.existsSync() || _old(pyz, 21)) {
      onStatus?.call('Preparando el reproductor de YouTube (solo la primera vez)…');
      await _download('$_release/yt-dlp', pyz);
    }
    if (pyz.existsSync() && await _runs('python3', [pyz.path, '--version'])) {
      // Esta versión no trae los scripts para YouTube: se le permite bajarlos.
      return _cmd = ['python3', pyz.path, '--remote-components', 'ejs:github'];
    }
    throw Exception('El ayudante de YouTube no abre en esta compu.');
  }

  /// Deno (motor de JavaScript que yt-dlp necesita para YouTube). Devuelve
  /// la ruta, o null si no se pudo (se intenta igual sin él).
  static Future<String?> _ensureDeno(void Function(String)? onStatus) async {
    if (Platform.isMacOS) return null;
    final dir = await _dir();
    final exe = File(p.join(dir.path, Platform.isWindows ? 'deno.exe' : 'deno'));
    if (!exe.existsSync() || _old(exe, 90)) {
      onStatus?.call('Preparando el reproductor de YouTube (solo la primera vez, puede tardar)…');
      final asset = Platform.isWindows ? 'deno-x86_64-pc-windows-msvc.zip' : 'deno-x86_64-unknown-linux-gnu.zip';
      try {
        final res = await http.get(Uri.parse('$_denoRelease/$asset'));
        if (res.statusCode == 200) {
          final zip = ZipDecoder().decodeBytes(res.bodyBytes);
          final entry = zip.files.firstWhere((f) => f.isFile && p.basename(f.name).startsWith('deno'));
          final tmp = File('${exe.path}.tmp');
          await tmp.writeAsBytes(entry.content as List<int>, flush: true);
          if (exe.existsSync()) await exe.delete();
          await tmp.rename(exe.path);
          if (!Platform.isWindows) await Process.run('chmod', ['+x', exe.path]);
        }
      } catch (_) {}
    }
    if (exe.existsSync() && await _runs(exe.path, ['--version'])) return exe.path;
    return null;
  }

  static bool? _node;
  static Future<bool> _hasNode() async => _node ??= await _runs('node', ['--version']);

  /// Enlace directo (hasta [maxHeight]p, o máxima calidad si es null) de un
  /// video de YouTube, con los encabezados que YouTube pide para entregarlo.
  /// Si YouTube solo da video y sonido por separado, [YtStream.audioUrl] trae
  /// el sonido. También devuelve las calidades y subtítulos disponibles.
  static Future<YtStream> directUrl(
    String url, {
    int? maxHeight = 720,
    void Function(String)? onStatus,
  }) async {
    final cmd = await _ensure(onStatus);
    final deno = await _ensureDeno(onStatus);
    // Node solo si de verdad está instalado (pasarlo sin tenerlo no ayuda).
    final node = deno == null && await _hasNode();
    onStatus?.call('Cargando el video de YouTube…');
    final format = maxHeight == null
        ? 'bv*+ba/b'
        : 'b[acodec!=none][vcodec!=none][height<=$maxHeight]/bv*[height<=$maxHeight]+ba/b/bv*+ba';
    final r = await Process.run(cmd.first, [
      ...cmd.skip(1),
      if (deno != null) ...['--js-runtimes', 'deno:$deno'],
      if (node) ...['--js-runtimes', 'node'],
      '--no-playlist',
      '--no-warnings',
      '-f',
      format,
      '-j',
      url,
    ]).timeout(const Duration(seconds: 120));

    Map<String, dynamic>? info;
    if (r.exitCode == 0) {
      for (final line in '${r.stdout}'.split('\n')) {
        if (!line.trimLeft().startsWith('{')) continue;
        try {
          info = jsonDecode(line) as Map<String, dynamic>;
          break;
        } catch (_) {}
      }
    }

    String? video, audio;
    Map? rawHeaders;
    if (info != null) {
      final parts = info['requested_formats'];
      if (parts is List && parts.isNotEmpty) {
        for (final f in parts.whereType<Map>()) {
          final u = f['url'];
          if (u is! String) continue;
          if (f['vcodec'] != 'none' && video == null) {
            video = u;
            rawHeaders = f['http_headers'] as Map?;
          } else if (f['acodec'] != 'none' && audio == null) {
            audio = u;
          }
        }
      }
      if (video == null && info['url'] is String) {
        video = info['url'] as String;
        audio = null;
      }
      rawHeaders ??= info['http_headers'] as Map?;
    }

    if (video == null || !video.startsWith('http')) {
      final err = '${r.stderr}';
      // Para poder revisar qué pasó.
      try {
        await File(p.join((await _dir()).path, 'yt-dlp-error.txt')).writeAsString(err);
      } catch (_) {}
      if (err.contains('Private video') || err.contains('Sign in')) {
        throw Exception('Ese video es privado o pide iniciar sesión en YouTube.');
      }
      if (deno == null && !node) {
        throw Exception('No se pudo preparar el motor que YouTube necesita '
            '(Deno). Revisa el internet y vuelve a intentar; si sigue, '
            'instala Node.js en la compu.');
      }
      final line = err.split('\n').lastWhere((l) => l.startsWith('ERROR'), orElse: () => '').trim();
      final detail = line.length > 220 ? '${line.substring(0, 220)}…' : line;
      throw Exception('YouTube no dejó abrir este video.${detail.isEmpty ? '' : '\n$detail'}');
    }
    final headers = <String, String>{
      if (rawHeaders != null)
        for (final e in rawHeaders.entries)
          if (e.value != null) '${e.key}': '${e.value}',
    };
    return (
      url: video,
      headers: headers,
      audioUrl: audio,
      heights: parseYtHeights(info!),
      subtitles: parseYtSubtitles(info),
    );
  }

  /// Descarga el archivo WebVTT de un subtítulo. Si YouTube rechaza el enlace
  /// directo, intenta bajarlo con yt-dlp cuando se pasa [videoUrl].
  static Future<String> fetchSubtitleVtt(
    YtSubtitle sub, {
    Map<String, String>? headers,
    String? videoUrl,
  }) async {
    try {
      final res = await http
          .get(Uri.parse(sub.url), headers: headers)
          .timeout(const Duration(seconds: 20));
      if (res.statusCode == 200) {
        final body = utf8.decode(res.bodyBytes);
        if (body.trim().isNotEmpty) return body;
      }
    } catch (_) {}
    if (videoUrl != null) {
      final vtt = await downloadBestSubtitleVtt(videoUrl, preferredLangs: [sub.lang]);
      if (vtt != null && vtt.trim().isNotEmpty) return vtt;
    }
    throw Exception('YouTube no dejó descargar los subtítulos ahora.');
  }

  /// Baja los mejores subtítulos disponibles (manuales o automáticos) en VTT.
  static Future<String?> downloadBestSubtitleVtt(
    String url, {
    List<String> preferredLangs = const ['es', 'en'],
  }) async {
    final cmd = await _ensure(null);
    final deno = await _ensureDeno(null);
    final node = deno == null && await _hasNode();
    final langs = <String>{
      for (final l in preferredLangs) ...[l, '$l-*'],
    }.join(',');
    final temp = await Directory.systemTemp.createTemp('kumo_subs_');
    try {
      await Process.run(cmd.first, [
        ...cmd.skip(1),
        if (deno != null) ...['--js-runtimes', 'deno:$deno'],
        if (node) ...['--js-runtimes', 'node'],
        '--no-playlist',
        '--no-warnings',
        '--skip-download',
        '--write-subs',
        '--write-auto-subs',
        '--sub-langs',
        langs,
        '--sub-format',
        'vtt',
        '-o',
        p.join(temp.path, 'sub.%(ext)s'),
        url,
      ]).timeout(const Duration(seconds: 60));

      final files = temp
          .listSync()
          .whereType<File>()
          .where((f) => f.path.toLowerCase().endsWith('.vtt'))
          .toList();
      if (files.isEmpty) return null;
      files.sort((a, b) {
        int rank(File f) {
          final name = p.basename(f.path).toLowerCase();
          for (var i = 0; i < preferredLangs.length; i++) {
            final l = preferredLangs[i].toLowerCase();
            if (name.contains('.$l.') || name.contains('.$l-')) return i;
          }
          return preferredLangs.length;
        }
        return rank(a).compareTo(rank(b));
      });
      return await files.first.readAsString();
    } finally {
      try {
        await temp.delete(recursive: true);
      } catch (_) {}
    }
  }
}

/// Alturas de video disponibles (ordenadas de menor a mayor), p. ej. [360, 720, 1080].
List<int> parseYtHeights(Map<String, dynamic> info) {
  final formats = info['formats'];
  if (formats is! List) return const [];
  final set = <int>{};
  for (final f in formats.whereType<Map>()) {
    if (f['vcodec'] == 'none') continue;
    final h = f['height'];
    if (h is num && h >= 144) set.add(h.round());
  }
  final out = set.toList()..sort();
  return out;
}

const _subLangNames = {
  'es': 'Español',
  'en': 'Inglés',
  'pt': 'Portugués',
  'fr': 'Francés',
  'de': 'Alemán',
  'it': 'Italiano',
  'ja': 'Japonés',
  'ko': 'Coreano',
  'zh': 'Chino',
  'zh-hans': 'Chino',
  'zh-hant': 'Chino trad.',
};

const _commonAutoLangs = {'es', 'en', 'pt', 'fr', 'de', 'it', 'ja', 'ko', 'zh-hans', 'zh-hant'};

/// Pistas de subtítulos VTT en [info] (primero manuales, luego automáticos útiles).
List<YtSubtitle> parseYtSubtitles(Map<String, dynamic> info) {
  String? pickVttUrl(Object? entries) {
    if (entries is! List) return null;
    for (final e in entries.whereType<Map>()) {
      if (e['ext'] == 'vtt' && e['url'] is String) return e['url'] as String;
    }
    return null;
  }

  String labelFor(String lang, {required bool auto}) {
    final clean = lang.replaceFirst(RegExp(r'-orig$'), '').toLowerCase();
    final base = clean.split('-').first;
    final name = _subLangNames[clean] ?? _subLangNames[base] ?? clean.toUpperCase();
    return auto ? '$name (auto)' : name;
  }

  final out = <YtSubtitle>[];
  final seen = <String>{};

  final manual = info['subtitles'];
  if (manual is Map) {
    for (final entry in manual.entries) {
      final lang = '${entry.key}';
      if (lang == 'live_chat') continue;
      final url = pickVttUrl(entry.value);
      if (url == null) continue;
      seen.add(lang.toLowerCase());
      out.add(YtSubtitle(lang: lang, label: labelFor(lang, auto: false), url: url));
    }
  }

  final videoLang = (info['language'] as String?)?.toLowerCase();
  final autoMap = info['automatic_captions'];
  if (autoMap is Map) {
    for (final entry in autoMap.entries) {
      final lang = '${entry.key}';
      final lower = lang.toLowerCase();
      final isOrig = lower.endsWith('-orig') || (videoLang != null && lower == videoLang);
      if (!isOrig && !_commonAutoLangs.contains(lower)) continue;
      final baseClean = lower.replaceFirst(RegExp(r'-orig$'), '');
      if (seen.contains(baseClean)) continue;
      final url = pickVttUrl(entry.value);
      if (url == null) continue;
      seen.add(baseClean);
      out.add(YtSubtitle(lang: lang, label: labelFor(lang, auto: true), url: url, auto: true));
    }
  }

  int priority(YtSubtitle s) {
    final l = s.lang.toLowerCase();
    final base = s.auto ? 10 : 0;
    if (l.startsWith('es')) return base;
    if (l.startsWith('en')) return base + 1;
    return base + 2;
  }

  out.sort((a, b) {
    final c = priority(a).compareTo(priority(b));
    return c != 0 ? c : a.label.compareTo(b.label);
  });
  return out;
}

/// Convierte un archivo WebVTT (incluidos subtítulos automáticos de YouTube)
/// en segmentos con tiempos sin repetir líneas superpuestas.
List<TranscriptSegment> parseVttSegments(String vtt) {
  final lines = vtt.replaceAll('\r\n', '\n').split('\n');
  final timeRe = RegExp(
    r'^(?:(\d{1,2}):)?(\d{2}):(\d{2})[.,](\d{3})\s+-->\s+(?:(\d{1,2}):)?(\d{2}):(\d{2})[.,](\d{3})',
  );
  int toMs(String? h, String m, String s, String ms) =>
      ((int.tryParse(h ?? '0') ?? 0) * 3600 + int.parse(m) * 60 + int.parse(s)) * 1000 +
      int.parse(ms);

  String cleanLine(String raw) => raw
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&nbsp;', ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  final out = <TranscriptSegment>[];
  String? lastLine;
  var i = 0;
  while (i < lines.length) {
    final m = timeRe.firstMatch(lines[i].trim());
    if (m == null) {
      i++;
      continue;
    }
    final start = toMs(m.group(1), m.group(2)!, m.group(3)!, m.group(4)!);
    final end = toMs(m.group(5), m.group(6)!, m.group(7)!, m.group(8)!);
    i++;
    final cueLines = <String>[];
    while (i < lines.length && lines[i].trim().isNotEmpty) {
      final cleaned = cleanLine(lines[i]);
      if (cleaned.isNotEmpty) cueLines.add(cleaned);
      i++;
    }
    if (cueLines.isEmpty) continue;
    // YouTube repite la última línea del bloque anterior al principio del nuevo.
    if (lastLine != null && cueLines.length > 1 && cueLines.first == lastLine) {
      cueLines.removeAt(0);
    } else if (lastLine != null && cueLines.length == 1 && cueLines.first == lastLine) {
      continue;
    }
    lastLine = cueLines.last;
    final text = cueLines.join(' ').trim();
    if (text.isEmpty) continue;
    if (out.isNotEmpty && out.last.text == text && end <= start + 150) continue;
    out.add(TranscriptSegment(startMs: start, endMs: end > start ? end : start + 1000, text: text));
  }
  return out;
}
