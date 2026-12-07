import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papigiras_app/dto/requestHito.dart';
import 'package:papigiras_app/lab/api_http.dart';
import 'package:papigiras_app/lab/media.dart';
import 'package:papigiras_app/lab/preferences.dart';
import 'package:papigiras_app/voice/hito_submission_status.dart';
import 'package:papigiras_app/voice/hito_submission_store.dart';
import 'package:papigiras_app/voice/verified_hito_upload.dart';
import 'package:papigiras_app/voice/voice_note_draft.dart';

class ReceiptServer implements HitoSubmissionApi {
  bool online = true,
      deleted = false,
      loseCreate = false,
      losePhoto = false,
      loseVoice = false;
  bool authorized = true, unavailableApi = false, failFinalRead = false;
  String? failPhoto, id, audioHash;
  int creates = 0, createCalls = 0, voiceCalls = 0, reads = 0;
  final hashes = <String>{};
  final photoCalls = <String, int>{};
  final events = <String>[];
  @override
  Future<void> ensureSession() async {
    if (!authorized) throw const LabApiException(401);
  }

  void connection() {
    if (!online) throw const SocketException('offline');
  }

  @override
  Future<HitoSubmissionStatus> status(String key, int tour) async {
    events.add('status');
    reads++;
    connection();
    if (unavailableApi) throw const LabApiException(404);
    if (failFinalRead && hashes.length == 10)
      throw const SocketException('status offline');
    return HitoSubmissionStatus(
      deleted
          ? 'deleted'
          : id == null
          ? 'not_started'
          : 'saved',
      id == null ? null : 123,
      Set.of(hashes),
      audioHash,
    );
  }

  @override
  Future<void> create(String key, RequestHito request) async {
    events.add('create');
    connection();
    createCalls++;
    if (id == null) {
      id = key;
      creates++;
    } else {
      expect(id, key);
    }
    if (loseCreate) {
      loseCreate = false;
      throw const SocketException('response lost after commit');
    }
  }

  @override
  Future<void> photo(int hito, int tour, XFile file) async {
    connection();
    final hash = sha256.convert(await file.readAsBytes()).toString();
    events.add('photo:$hash');
    photoCalls.update(hash, (n) => n + 1, ifAbsent: () => 1);
    if (hash == failPhoto)
      throw const SocketException('interrupted before commit');
    hashes.add(hash);
    if (losePhoto) {
      losePhoto = false;
      throw const SocketException('response lost after photo commit');
    }
  }

  @override
  Future<void> voice(int hito, int tour, VoiceNoteDraft note) async {
    connection();
    events.add('voice');
    voiceCalls++;
    audioHash = sha256.convert(await note.file.readAsBytes()).toString();
    if (loseVoice) {
      loseVoice = false;
      throw const SocketException('response lost after voice commit');
    }
  }
}

RequestHito verificationRequest() => RequestHito(
  titulo: 'Hito sintético',
  descripcion: 'Prueba',
  ubicacion: 'Punto de prueba',
  notaCierre: '',
  latitud: '-33.4',
  longitud: '-70.6',
  hora: '12:00',
  idTour: 31,
  fecha: '2026-12-07',
);
List<XFile> verificationPhotos() => List.generate(
  10,
  (i) => XFile.fromData(Uint8List.fromList([i, 1, 2, 3]), name: '$i.jpg'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late ReceiptServer server;
  late HitoSubmissionStore store;
  late VerifiedHitoUpload upload;
  var preparations = 0;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('hito-verification-test-');
    server = ReceiptServer();
    preparations = 0;
    store = HitoSubmissionStore(
      7,
      31,
      root: () async => root,
      prepare: (file) async {
        preparations++;
        return file.readAsBytes();
      },
    );
    upload = VerifiedHitoUpload(server, store, delay: (_) async {});
  });
  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });
  test(
    'lost creation response is recovered by GET without a second creation',
    () async {
      server.loseCreate = true;
      await upload.run(
        hito: verificationRequest(),
        photos: verificationPhotos(),
      );
      expect(server.creates, 1);
      expect(server.createCalls, 1);
      expect(server.hashes.length, 10);
      expect(upload.finished, isTrue);
      expect(server.events.take(3), ['status', 'create', 'status']);
      expect(await store.load(), isNull);
    },
  );
  test('photo saved but response lost is verified and never resent', () async {
    server.losePhoto = true;
    await upload.run(hito: verificationRequest(), photos: verificationPhotos());
    expect(server.photoCalls.values, everyElement(1));
    expect(server.hashes.length, 10);
    expect(upload.savedPhotos, 10);
  });
  test(
    'restart preserves UUID and exact files; only missing photos are sent',
    () async {
      server.failPhoto = sha256.convert([3, 1, 2, 3]).toString();
      await expectLater(
        upload.run(hito: verificationRequest(), photos: verificationPhotos()),
        throwsA(isA<PendingHitoVerification>()),
      );
      expect(server.hashes.length, 3);
      expect(upload.retryPending, isTrue);
      final originalId = upload.draft!.id;
      final restoredStore = HitoSubmissionStore(
        7,
        31,
        root: () async => root,
        prepare: (_) async => throw StateError('must not recompress'),
      );
      final resumed = VerifiedHitoUpload(
        server,
        restoredStore,
        delay: (_) async {},
      );
      final draft = (await resumed.restore())!;
      expect(draft.id, originalId);
      expect(resumed.retryPending, isTrue);
      server.failPhoto = null;
      await resumed.run(
        hito: draft.request,
        photos: draft.photos,
        voice: draft.voice,
      );
      expect(server.creates, 1);
      expect(server.createCalls, 1);
      expect(server.hashes.length, 10);
      expect(preparations, 10);
      for (var i = 0; i < 3; i++)
        expect(server.photoCalls[sha256.convert([i, 1, 2, 3]).toString()], 1);
    },
  );
  test(
    'no blind mutation while status is unreachable; reconnect resumes same journal',
    () async {
      server.online = false;
      await expectLater(
        upload.run(hito: verificationRequest(), photos: verificationPhotos()),
        throwsA(isA<PendingHitoVerification>()),
      );
      final id = upload.draft!.id;
      expect(server.createCalls, 0);
      expect(server.photoCalls, isEmpty);
      server.online = true;
      await upload.run(
        hito: verificationRequest(),
        photos: verificationPhotos(),
      );
      expect(server.id, id);
      expect(server.creates, 1);
      expect(server.hashes.length, 10);
      expect(preparations, 10);
    },
  );
  test(
    'all photos saved but final status unavailable remains pending then verifies without reupload',
    () async {
      server.failFinalRead = true;
      await expectLater(
        upload.run(hito: verificationRequest(), photos: verificationPhotos()),
        throwsA(isA<PendingHitoVerification>()),
      );
      expect(server.hashes.length, 10);
      expect(upload.finished, isFalse);
      server.failFinalRead = false;
      await upload.run(
        hito: verificationRequest(),
        photos: verificationPhotos(),
      );
      expect(server.photoCalls.values, everyElement(1));
      expect(upload.finished, isTrue);
    },
  );
  test(
    'voice response lost verifies the same voice checksum without a second upload',
    () async {
      server.loseVoice = true;
      final voice = VoiceNoteDraft(
        file: XFile.fromData(Uint8List(100)),
        duration: const Duration(seconds: 1),
        byteLength: 100,
      );
      await upload.run(
        hito: verificationRequest(),
        photos: verificationPhotos(),
        voice: voice,
      );
      expect(server.voiceCalls, 1);
      expect(upload.finished, isTrue);
    },
  );
  test(
    'backend without verification API never falls back to legacy create',
    () async {
      server.unavailableApi = true;
      await expectLater(
        upload.run(hito: verificationRequest(), photos: verificationPhotos()),
        throwsA(isA<LabApiException>()),
      );
      expect(server.createCalls, 0);
      expect(upload.pending, isTrue);
      expect(upload.retryPending, isFalse);
      expect(upload.message, contains('actualización de envíos'));
    },
  );
  test('deleted hito is never recreated or given more photos', () async {
    server.failPhoto = sha256.convert([0, 1, 2, 3]).toString();
    await expectLater(
      upload.run(hito: verificationRequest(), photos: verificationPhotos()),
      throwsA(isA<PendingHitoVerification>()),
    );
    server.deleted = true;
    final count = server.photoCalls.values.fold<int>(0, (a, b) => a + b);
    await expectLater(
      upload.run(hito: verificationRequest(), photos: verificationPhotos()),
      throwsA(isA<StoppedHitoSubmission>()),
    );
    expect(server.creates, 1);
    expect(server.photoCalls.values.fold<int>(0, (a, b) => a + b), count);
    expect(upload.retryPending, isFalse);
  });
  test(
    'pending files are private to coordinator and tour and never store tokens',
    () async {
      await store.save(verificationRequest(), verificationPhotos(), null);
      expect(
        await HitoSubmissionStore(8, 31, root: () async => root).load(),
        isNull,
      );
      expect(
        await HitoSubmissionStore(7, 32, root: () async => root).load(),
        isNull,
      );
      final text = await File(
        '${(await store.directory()).path}/manifest.json',
      ).readAsString();
      expect(text, isNot(contains('token')));
      expect(jsonDecode(text)['coordinatorId'], 7);
    },
  );
  test('session loss cannot resume another account pending job', () async {
    server.online = false;
    await expectLater(
      upload.run(hito: verificationRequest(), photos: verificationPhotos()),
      throwsA(isA<PendingHitoVerification>()),
    );
    server.online = true;
    server.authorized = false;
    await expectLater(
      upload.run(hito: verificationRequest(), photos: verificationPhotos()),
      throwsA(isA<LabApiException>()),
    );
    expect(server.creates, 0);
    expect(server.photoCalls, isEmpty);
    expect(upload.retryPending, isFalse);
  });
  test('corrupt saved photo is not replaced by different bytes', () async {
    final draft = await store.save(
      verificationRequest(),
      verificationPhotos(),
      null,
    );
    await File(draft.photos.first.path).writeAsBytes([99]);
    await expectLater(
      upload.run(hito: draft.request, photos: draft.photos),
      throwsA(isA<StoppedHitoSubmission>()),
    );
    expect(server.photoCalls, isEmpty);
    expect(upload.message, contains('dañada'));
  });
  test('duplicate selections map to the same persisted photo', () async {
    final photo = verificationPhotos().first;
    await upload.run(hito: verificationRequest(), photos: [photo, photo]);
    expect(upload.totalPhotos, 1);
    expect(upload.savedPhotos, 1);
    expect(server.photoCalls.values.single, 1);
  });
  test('invalid status payload cannot be mistaken for saved', () {
    for (final json in <Map<String, dynamic>>[
      {'state': 'saved', 'hitoId': null, 'photoHashes': []},
      {
        'state': 'saved',
        'hitoId': 1,
        'photoHashes': ['invalid'],
      },
      {'state': 'unknown', 'hitoId': 1, 'photoHashes': []},
    ]) {
      expect(() => HitoSubmissionStatus.fromJson(json), throwsFormatException);
    }
  });
}
