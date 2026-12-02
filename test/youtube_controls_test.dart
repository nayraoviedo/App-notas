import 'dart:convert';

import 'package:app_notas/features/transcription/data/groq_transcription.dart';
import 'package:app_notas/features/transcription/domain/transcription_service.dart';
import 'package:app_notas/features/video/data/yt_dlp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('extrae calidades y subtítulos de la respuesta de yt-dlp', () {
    final info = <String, dynamic>{
      'language': 'es',
      'formats': [
        {'vcodec': 'none', 'acodec': 'opus', 'height': null},
        {'vcodec': 'avc1', 'height': 1080},
        {'vcodec': 'vp9', 'height': 720},
        {'vcodec': 'avc1', 'height': 720},
        {'vcodec': 'avc1', 'height': 360},
        {'vcodec': 'avc1', 'height': 90},
      ],
      'subtitles': {
        'live_chat': [
          {'ext': 'json', 'url': 'https://example.com/chat'}
        ],
        'en': [
          {'ext': 'vtt', 'url': 'https://example.com/en.vtt'}
        ],
        'es': [
          {'ext': 'srv1', 'url': 'https://example.com/es.srv1'},
          {'ext': 'vtt', 'url': 'https://example.com/es.vtt'}
        ],
      },
      'automatic_captions': {
        'es': [
          {'ext': 'vtt', 'url': 'https://example.com/es-auto.vtt'}
        ],
        'pt': [
          {'ext': 'vtt', 'url': 'https://example.com/pt-auto.vtt'}
        ],
        'af': [
          {'ext': 'vtt', 'url': 'https://example.com/af-auto.vtt'}
        ],
      },
    };

    expect(parseYtHeights(info), [360, 720, 1080]);
    final subs = parseYtSubtitles(info);
    expect(subs.map((s) => (s.lang, s.label, s.auto)).toList(), [
      ('es', 'Español', false),
      ('en', 'Inglés', false),
      ('pt', 'Portugués (auto)', true),
    ]);
  });

  test('parsea WebVTT de YouTube sin repetir líneas superpuestas', () {
    const vtt = '''WEBVTT
Kind: captions
Language: es

00:00:01.000 --> 00:00:03.500
Hola <00:00:01.500><c>clase</c>

00:00:03.500 --> 00:00:03.510
Hola clase

00:00:03.510 --> 00:00:06.000
Hola clase
Hoy vemos &amp; analizamos células
''';
    final segs = parseVttSegments(vtt);
    expect(segs.length, 2);
    expect(segs[0].startMs, 1000);
    expect(segs[0].text, 'Hola clase');
    expect(segs[1].startMs, 3510);
    expect(segs[1].text, 'Hoy vemos & analizamos células');
  });

  test('prueba clave de Gemini y muestra errores claros', () async {
    final okClient = MockClient((req) async {
      expect(req.headers['x-goog-api-key'], 'AIza-ok');
      expect(req.url.path, '/v1beta/models/gemini-3.6-flash');
      return http.Response('{}', 200);
    });
    expect(
      await testGeminiKey(apiKey: 'AIza-ok', model: 'gemini-3.6-flash', client: okClient),
      contains('gemini-3.6-flash'),
    );

    final badKeyClient = MockClient((_) async => http.Response(
          jsonEncode({
            'error': {'message': 'API key not valid. Please pass a valid API key.'}
          }),
          400,
        ));
    await expectLater(
      GeminiTranscriber(apiKey: 'bad', model: 'gemini-3.6-flash', client: badKeyClient)
          .transcribe('https://www.youtube.com/watch?v=dQw4w9WgXcQ'),
      throwsA(isA<TranscriptionException>().having((e) => e.badKey, 'badKey', true)),
    );

    final missingModelClient = MockClient((_) async => http.Response(
          jsonEncode({
            'error': {'message': 'models/gemini-viejo is not found'}
          }),
          404,
        ));
    await expectLater(
      testGeminiKey(apiKey: 'AIza', model: 'gemini-viejo', client: missingModelClient),
      throwsA(
        isA<TranscriptionException>()
            .having((e) => e.message, 'message', contains('gemini-viejo'))
            .having((e) => e.badKey, 'badKey', false),
      ),
    );
  });

  test('prueba clave de Groq', () async {
    final ok = MockClient((_) async => http.Response('{"data":[]}', 200));
    expect(await testGroqKey(apiKey: 'gsk_ok', client: ok), contains('válida'));

    final bad = MockClient((_) async => http.Response('{}', 401));
    await expectLater(
      testGroqKey(apiKey: 'gsk_bad', client: bad),
      throwsA(isA<TranscriptionException>().having((e) => e.badKey, 'badKey', true)),
    );
  });
}
