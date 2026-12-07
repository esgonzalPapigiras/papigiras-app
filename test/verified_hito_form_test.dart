import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papigiras_app/dto/TourSales.dart';
import 'package:papigiras_app/lab/fixtures.dart';
import 'package:papigiras_app/lab/media.dart';
import 'package:papigiras_app/lab/mode.dart';
import 'package:papigiras_app/lab/preferences.dart';
import 'package:papigiras_app/pages/coordinator/addHito.dart';
import 'package:papigiras_app/voice/hito_submission_store.dart';
import 'package:papigiras_app/voice/verified_hito_upload.dart';
import 'verified_hito_upload_test.dart' show ReceiptServer, verificationRequest;
import 'voice_recorder_widget_test.dart' show FakeRecorder;

void main() {
  late Directory root;
  late HitoSubmissionStore store;
  late ReceiptServer server;
  setUp(() async {
    LabMode.useFixturesForTests(true);
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('verified-hito-ui-');
    store = HitoSubmissionStore(
      7,
      31,
      root: () async => root,
      prepare: (file) => file.readAsBytes(),
    );
    await store.save(verificationRequest(), [
      XFile.fromData(TileProvider.transparentImage, name: 'photo.png'),
    ], null);
    server = ReceiptServer()..online = false;
  });
  tearDown(() async {
    LabMode.useFixturesForTests(false);
    await root.delete(recursive: true);
  });
  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<VerifiedHitoUpload> open(WidgetTester tester) async {
    final upload = VerifiedHitoUpload(server, store, delay: (_) async {});
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      MaterialApp(
        home: HitoAddCoordScreen(
          login: TourSales.fromCoordinatorTour(
            coordinator: LabFixtures.coordinator,
            tour: LabFixtures.tour,
          ),
          verification: upload,
          recorder: FakeRecorder(),
        ),
      ),
    );
    await flush(tester);
    return upload;
  }

  testWidgets(
    'restores journal and automatically verifies missing photo on reconnect',
    (tester) async {
      final upload = await open(tester);
      expect(upload.pending, true);
      expect(upload.retryPending, true);
      expect(server.creates, 0);
      expect(find.textContaining('Envío pendiente'), findsOneWidget);
      expect(find.text('Verificar y continuar'), findsOneWidget);
      expect(find.textContaining('no pudimos confirmar'), findsNothing);
      server.online = true;
      await tester.pump(const Duration(seconds: 11));
      await flush(tester);
      expect(
        upload.finished,
        true,
        reason: '${upload.message}; ${server.events}; ${upload.state?.state}',
      );
      expect(server.creates, 1);
      expect(server.hashes.length, 1);
      expect(server.photoCalls.values.single, 1);
      expect(await tester.runAsync(store.load), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
  testWidgets('closing and reopening resumes the same persisted ID', (
    tester,
  ) async {
    final upload = await open(tester);
    final id = upload.draft!.id;
    expect(server.creates, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    server.online = true;
    await tester.pump(const Duration(seconds: 11));
    expect(
      server.creates,
      0,
      reason: 'A closed composer must not run its retry timer',
    );
    final restored = await open(tester);
    await flush(tester);
    expect(
      restored.finished,
      true,
      reason: '${restored.message}; ${server.events}',
    );
    expect(server.id, id);
    expect(server.creates, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}
