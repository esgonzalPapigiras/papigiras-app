import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:papigiras_app/lab/api_http.dart';
import 'package:papigiras_app/lab/media.dart';
import 'package:papigiras_app/lab/mode.dart';
import 'package:papigiras_app/lab/preferences.dart';
import 'package:papigiras_app/provider/coordinatorProvider.dart';
import 'verified_hito_upload_test.dart' show verificationRequest;
import 'hito_photo_uploader_test.dart' show UploadTransport, response;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    LabMode.useFixturesForTests(false);
    SharedPreferences.setMockInitialValues({
      'token': 'synthetic',
      'tokenExpiry': DateTime.now()
          .add(const Duration(hours: 1))
          .toIso8601String(),
    });
  });
  const id = '11111111-1111-4111-8111-111111111111';
  test(
    'status and idempotent create use authenticated receipt contract',
    () async {
      final seen = <http.Request>[];
      final provider = CoordinatorProviders(
        client: LabApiClient(
          transport: MockClient((request) async {
            seen.add(request);
            expect(
              request.url.path,
              '/app/services/coordinator/hito-submissions/$id',
            );
            expect(request.headers['authorization'], 'synthetic');
            return http.Response(
              jsonEncode({
                'state': 'saved',
                'hitoId': 123,
                'photoHashes': [],
                'audioHash': null,
              }),
              200,
            );
          }),
        ),
      );
      addTearDown(provider.dispose);
      expect((await provider.hitoSubmissionStatus(id, 31)).hitoId, 123);
      expect(seen.first.url.queryParameters, {'tourId': '31'});
      await provider.createHitoSubmission(id, verificationRequest());
      expect(seen.last.method, 'POST');
      expect(jsonDecode(seen.last.body), verificationRequest().toJson());
    },
  );
  test(
    'prepared photo is sent unchanged once; receipt runner owns retries',
    () async {
      var calls = 0;
      final provider = CoordinatorProviders(
        client: LabApiClient(
          transport: UploadTransport((request, body) async {
            calls++;
            expect(request.fields, {'hitoId': '123', 'tourId': '31'});
            expect(request.files.length, 1);
            expect(body, contains('already-compressed-photo'));
            return response(503);
          }),
        ),
      );
      addTearDown(provider.dispose);
      await expectLater(
        provider.uploadPreparedHitoPhoto(
          123,
          31,
          XFile.fromData(
            Uint8List.fromList(utf8.encode('already-compressed-photo')),
            name: 'p.jpg',
          ),
        ),
        throwsA(isA<LabApiException>()),
      );
      expect(calls, 1);
    },
  );
  test('unauthenticated verification performs no request', () async {
    SharedPreferences.setMockInitialValues({});
    var calls = 0;
    final provider = CoordinatorProviders(
      client: LabApiClient(
        transport: MockClient((_) async {
          calls++;
          return http.Response('{}', 200);
        }),
      ),
    );
    addTearDown(provider.dispose);
    await expectLater(
      provider.hitoSubmissionStatus(id, 31),
      throwsA(isA<LabApiException>()),
    );
    expect(calls, 0);
  });
}
