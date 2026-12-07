import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:http/http.dart' as http;
import 'package:papigiras_app/lab/api_http.dart';
import 'package:papigiras_app/lab/session.dart';
import 'package:papigiras_app/lab/preferences.dart';
import 'package:papigiras_app/lab/mode.dart';
import 'package:papigiras_app/provider/coordinatorProvider.dart';
import 'package:papigiras_app/voice/hito_photo_uploader.dart';

class UploadTransport extends http.BaseClient {
  UploadTransport(this.handle);
  final Future<http.StreamedResponse> Function(http.MultipartRequest, String)
  handle;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = await request.finalize().toBytes();
    return handle(request as http.MultipartRequest, latin1.decode(body));
  }
}

http.StreamedResponse response(int status) =>
    http.StreamedResponse(const Stream<List<int>>.empty(), status);

class SyntheticCompression extends FlutterImageCompressPlatform {
  int calls = 0;
  @override
  Future<Uint8List> compressWithList(
    Uint8List image, {
    int minWidth = 1920,
    int minHeight = 1080,
    int quality = 95,
    int rotate = 0,
    int inSampleSize = 1,
    bool autoCorrectionAngle = true,
    CompressFormat format = CompressFormat.jpeg,
    bool keepExif = false,
  }) async {
    calls++;
    expect([minWidth, minHeight, quality], [1280, 1280, 70]);
    return image;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final photos = List.generate(10, (i) => XFile('synthetic-photo-$i.jpg'));
  Future<Uint8List> prepare(XFile file) async =>
      Uint8List.fromList(utf8.encode(file.name));
  Future<void> noDelay(Duration _) async {}

  test(
    'coordinator provider uploads ten individual photos with HD compression settings',
    () async {
      LabMode.useFixturesForTests(false);
      final previous = FlutterImageCompressPlatform.instance;
      final compression = SyntheticCompression();
      FlutterImageCompressPlatform.instance = compression;
      addTearDown(() => FlutterImageCompressPlatform.instance = previous);
      var calls = 0;
      final provider = CoordinatorProviders(
        client: LabApiClient(
          transport: UploadTransport((request, _) async {
            calls++;
            expect(request.files, hasLength(1));
            expect(compression.calls, calls);
            return response(200);
          }),
        ),
      );
      addTearDown(provider.dispose);
      await provider.addHitoFoto(
        11,
        '31',
        List.generate(
          10,
          (i) => XFile.fromData(Uint8List.fromList([i, 1, 2]), name: '$i.jpg'),
        ),
      );
      expect(calls, 10);
    },
  );

  test(
    'ten photos use sequential single-file requests; lost confirmation retries identical bytes',
    () async {
      final stored = <String>{};
      final prepared = <String>[];
      final bodies = <String>[];
      var requests = 0;
      final client = LabApiClient(
        transport: UploadTransport((request, body) async {
          requests++;
          expect(request.url.path, '/app/services/create-hito/fotos');
          expect(request.fields, {'hitoId': '11', 'tourId': '31'});
          expect(request.files, hasLength(1));
          expect(request.headers['Authorization'], 'synthetic');
          final name = request.files.single.filename!;
          expect(body, contains(name));
          stored.add(name);
          bodies.add(body);
          if (requests == 4)
            throw const SocketException('lost response after commit');
          return response(200);
        }),
      );
      addTearDown(client.close);
      await HitoPhotoUploader(
        client,
        prepare: (file) async {
          // The next image is not prepared until all prior ones are confirmed.
          expect(stored.length, prepared.length);
          prepared.add(file.name);
          return prepare(file);
        },
        delay: noDelay,
      ).upload(hitoId: 11, tourId: '31', photos: photos, token: 'synthetic');
      expect(requests, 11);
      expect(prepared, hasLength(10));
      expect(stored, hasLength(10));
      // Multipart boundaries change, but image bytes and filename do not.
      expect(bodies[3], contains('synthetic-photo-3.jpg'));
      expect(bodies[4], contains('synthetic-photo-3.jpg'));
    },
  );

  for (final status in [408, 429, 500, 502, 503, 504]) {
    test('retries temporary HTTP $status', () async {
      var calls = 0;
      final client = LabApiClient(
        transport: UploadTransport(
          (_, __) async => response(++calls == 1 ? status : 200),
        ),
      );
      addTearDown(client.close);
      await HitoPhotoUploader(client, prepare: prepare, delay: noDelay).upload(
        hitoId: 11,
        tourId: '31',
        photos: photos.take(1).toList(),
        token: 'synthetic',
      );
      expect(calls, 2);
    });
  }

  for (final status in [400, 401, 403, 404, 413, 422]) {
    test('never retries rejection $status or sends later photos', () async {
      var calls = 0;
      final client = LabApiClient(
        invalidateOnUnauthorized: false,
        transport: UploadTransport((_, __) async {
          calls++;
          return response(status);
        }),
      );
      addTearDown(client.close);
      await expectLater(
        HitoPhotoUploader(
          client,
          prepare: prepare,
          delay: noDelay,
        ).upload(hitoId: 11, tourId: '31', photos: photos, token: 'synthetic'),
        throwsA(isA<LabApiException>()),
      );
      expect(calls, 1);
    });
  }

  test(
    'persistent disconnect stops after three attempts without false success',
    () async {
      var calls = 0;
      var preparations = 0;
      final client = LabApiClient(
        transport: UploadTransport((_, __) async {
          calls++;
          throw const SocketException('offline');
        }),
      );
      addTearDown(client.close);
      await expectLater(
        HitoPhotoUploader(
          client,
          prepare: (file) {
            preparations++;
            return prepare(file);
          },
          delay: noDelay,
        ).upload(hitoId: 11, tourId: '31', photos: photos, token: 'synthetic'),
        throwsA(isA<SocketException>()),
      );
      expect(calls, 3);
      expect(preparations, 1);
    },
  );

  test(
    'successful storage receipt remains confirmed if response body disconnects',
    () async {
      var calls = 0;
      final client = LabApiClient(
        transport: UploadTransport((_, __) async {
          if (++calls == 1)
            return http.StreamedResponse(
              Stream.error(TimeoutException('lost body')),
              200,
            );
          return response(200);
        }),
      );
      addTearDown(client.close);
      await HitoPhotoUploader(client, prepare: prepare, delay: noDelay).upload(
        hitoId: 11,
        tourId: '31',
        photos: photos.take(1).toList(),
        token: 'synthetic',
      );
      expect(calls, 1);
    },
  );

  test('session replacement during backoff prevents retry', () async {
    var calls = 0;
    final client = LabApiClient(
      transport: UploadTransport((_, __) async {
        calls++;
        throw const SocketException('offline');
      }),
    );
    addTearDown(client.close);
    await expectLater(
      HitoPhotoUploader(
        client,
        prepare: prepare,
        delay: (_) async {
          await LabSession.clear(await SharedPreferences.getInstance());
        },
      ).upload(hitoId: 11, tourId: '31', photos: photos, token: 'synthetic'),
      throwsA(isA<LabApiException>()),
    );
    expect(calls, 1);
  });
  for (final error in [
    const HandshakeException('TLS rejected'),
    StateError('unexpected'),
  ]) {
    test('does not retry non-transient ${error.runtimeType}', () async {
      var calls = 0;
      final client = LabApiClient(
        transport: UploadTransport((_, __) async {
          calls++;
          throw error;
        }),
      );
      addTearDown(client.close);
      await expectLater(
        HitoPhotoUploader(
          client,
          prepare: prepare,
          delay: noDelay,
        ).upload(hitoId: 11, tourId: '31', photos: photos, token: 'synthetic'),
        throwsA(same(error)),
      );
      expect(calls, 1);
    });
  }

  test('compression failure sends no request', () async {
    var calls = 0;
    final client = LabApiClient(
      transport: UploadTransport((_, __) async {
        calls++;
        return response(200);
      }),
    );
    addTearDown(client.close);
    await expectLater(
      HitoPhotoUploader(
        client,
        prepare: (_) async => throw const FormatException('invalid image'),
        delay: noDelay,
      ).upload(hitoId: 11, tourId: '31', photos: photos, token: 'synthetic'),
      throwsA(isA<FormatException>()),
    );
    expect(calls, 0);
  });

  test(
    'session replacement during compression sends no stale credential',
    () async {
      var calls = 0;
      final client = LabApiClient(
        transport: UploadTransport((_, __) async {
          calls++;
          return response(200);
        }),
      );
      addTearDown(client.close);
      await expectLater(
        HitoPhotoUploader(
          client,
          prepare: (file) async {
            await LabSession.clear(await SharedPreferences.getInstance());
            return prepare(file);
          },
          delay: noDelay,
        ).upload(hitoId: 11, tourId: '31', photos: photos, token: 'synthetic'),
        throwsA(isA<LabApiException>()),
      );
      expect(calls, 0);
    },
  );

  test(
    'non-photo callers retain existing connection error presentation',
    () async {
      final client = LabApiClient(
        transport: UploadTransport(
          (_, __) async => throw const SocketException('offline'),
        ),
      );
      addTearDown(client.close);
      await expectLater(
        client.send(
          http.MultipartRequest(
            'POST',
            LabApi.uri('/app/services/create-hito/fotos'),
          ),
        ),
        throwsA(
          predicate((error) => error is Exception && error is! SocketException),
        ),
      );
    },
  );
}
