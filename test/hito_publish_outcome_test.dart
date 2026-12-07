import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:papigiras_app/dto/binnacle.dart';
import 'package:papigiras_app/dto/requestHito.dart';
import 'package:papigiras_app/lab/api_http.dart';
import 'package:papigiras_app/lab/fixtures.dart';
import 'package:papigiras_app/lab/media.dart';
import 'package:papigiras_app/lab/preferences.dart';
import 'package:papigiras_app/provider/coordinatorProvider.dart';
import 'package:papigiras_app/voice/hito_photo_uploader.dart';
import 'package:papigiras_app/voice/hito_publisher.dart';
import 'package:papigiras_app/voice/voice_note_draft.dart';
import 'package:papigiras_app/voice/voice_note_metadata.dart';
import 'hito_photo_uploader_test.dart' show UploadTransport, response;

class OutcomeProvider extends CoordinatorProviders {
  OutcomeProvider(this.photoClient);
  final LabApiClient photoClient;
  Object? createFailure;
  bool compressionFails = false;
  bool voiceFails = false;
  int creates = 0, voiceCalls = 0;
  @override
  Future<ConsolidatedTourSalesDTO> addHito(RequestHito request) async {
    creates++;
    if (createFailure != null) throw createFailure!;
    return LabFixtures.hitos.first;
  }

  @override
  Future<void> addHitoFoto(
    int hito,
    String tour,
    List<XFile> photos, {
    ValueChanged<HitoPublishProgress>? onProgress,
  }) =>
      HitoPhotoUploader(
        photoClient,
        prepare: (_) async {
          if (compressionFails)
            throw const FormatException('synthetic compression failure');
          return Uint8List.fromList([1, 2, 3]);
        },
        delay: (_) async {},
      ).upload(
        hitoId: hito,
        tourId: tour,
        photos: photos,
        token: 'synthetic',
        onProgress: onProgress,
      );
  @override
  Future<VoiceNoteMetadata> addHitoVoice(
    int hito,
    int tour,
    VoiceNoteDraft voice, {
    ValueChanged<HitoPublishProgress>? onProgress,
  }) async {
    voiceCalls++;
    if (voiceFails) throw TimeoutException('lost voice response');
    return const VoiceNoteMetadata(
      id: 'synthetic',
      durationMs: 1000,
      sizeBytes: 100,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final hito = RequestHito(
    titulo: 'Prueba',
    descripcion: 'Prueba',
    ubicacion: 'Prueba',
    notaCierre: '',
    latitud: '0',
    longitud: '0',
    hora: '12:00',
    idTour: 31,
    fecha: '2026-12-07',
  );
  final photos = List.generate(10, (i) => XFile('photo-$i.jpg'));
  final voice = VoiceNoteDraft(
    file: XFile('voice.wav'),
    duration: const Duration(seconds: 1),
    byteLength: 100,
  );
  OutcomeProvider provider(
    Future<http.StreamedResponse> Function(http.MultipartRequest, String)
    handler,
  ) {
    final client = LabApiClient(
      transport: UploadTransport(handler),
      invalidateOnUnauthorized: false,
    );
    final result = OutcomeProvider(client);
    addTearDown(client.close);
    addTearDown(result.dispose);
    return result;
  }

  test(
    'lost creation response never claims the hito was saved or sends attachments',
    () async {
      var sent = 0;
      final p = provider((_, __) async {
        sent++;
        return response(200);
      })..createFailure = TimeoutException('lost');
      final publisher = HitoPublisher(p);
      addTearDown(publisher.dispose);
      await expectLater(
        publisher.publish(hito: hito, photos: photos, voice: voice),
        throwsA(isA<TimeoutException>()),
      );
      expect(publisher.createdHitoId, isNull);
      expect(
        publisher.failureMessage,
        contains('No pudimos confirmar si se guardó el hito'),
      );
      expect(
        publisher.failureMessage,
        isNot(contains('El hito está guardado')),
      );
      expect(sent, 0);
      expect(p.voiceCalls, 0);
      expect(publisher.requiresReview, isTrue);
    },
  );

  test(
    '3 receipts then lost response reports 3 confirmed, 1 uncertain, 6 not sent',
    () async {
      var sent = 0;
      final p = provider((_, __) async {
        if (++sent > 3) throw const SocketException('lost');
        return response(200);
      });
      final publisher = HitoPublisher(p);
      addTearDown(publisher.dispose);
      await expectLater(
        publisher.publish(hito: hito, photos: photos, voice: voice),
        throwsA(isA<SocketException>()),
      );
      expect(sent, 6);
      expect(publisher.confirmedPhotos, 3);
      expect(
        publisher.failureMessage,
        contains('Fotos confirmadas por el servidor: 3 de 10.'),
      );
      expect(publisher.failureMessage, contains('si se guardó la foto 4'));
      expect(
        publisher.failureMessage,
        contains('Las 6 fotos siguientes no se enviaron.'),
      );
      expect(
        publisher.failureMessage,
        contains('La nota de voz todavía no se envió.'),
      );
      expect(publisher.requiresReview, isTrue);
      expect(p.creates, 1);
      expect(p.voiceCalls, 0);
    },
  );

  test(
    'explicit first rejection says zero confirmed without inventing uncertainty',
    () async {
      final p = provider((_, __) async => response(413));
      final publisher = HitoPublisher(p);
      addTearDown(publisher.dispose);
      await expectLater(
        publisher.publish(hito: hito, photos: photos),
        throwsA(isA<LabApiException>()),
      );
      expect(publisher.failureMessage, contains('El hito está guardado.'));
      expect(publisher.failureMessage, contains('0 de 10'));
      expect(
        publisher.failureMessage,
        isNot(contains('Puede haberse guardado')),
      );
      expect(publisher.requiresReview, isFalse);
    },
  );

  test('compression failure cannot claim photos were sent or saved', () async {
    var sent = 0;
    final p = provider((_, __) async {
      sent++;
      return response(200);
    })..compressionFails = true;
    final publisher = HitoPublisher(p);
    addTearDown(publisher.dispose);
    await expectLater(
      publisher.publish(hito: hito, photos: photos),
      throwsA(isA<FormatException>()),
    );
    expect(publisher.confirmedPhotos, 0);
    expect(sent, 0);
    expect(publisher.failureMessage, contains('0 de 10'));
    expect(publisher.requiresReview, isFalse);
  });

  test(
    'a later authorization rejection does not erase an earlier uncertain attempt',
    () async {
      var sent = 0;
      final p = provider((_, __) async {
        if (++sent == 1) throw const SocketException('saved but response lost');
        return response(401);
      });
      final publisher = HitoPublisher(p);
      addTearDown(publisher.dispose);
      await expectLater(
        publisher.publish(hito: hito, photos: photos),
        throwsA(isA<LabApiException>()),
      );
      expect(publisher.requiresReview, isTrue);
      expect(publisher.confirmedPhotos, 0);
      expect(publisher.failureMessage, contains('si se guardó la foto 1'));
    },
  );

  test(
    'ten confirmed photos plus failed voice never reports missing photos',
    () async {
      var sent = 0;
      final p = provider((_, __) async {
        sent++;
        return response(200);
      })..voiceFails = true;
      final publisher = HitoPublisher(p);
      addTearDown(publisher.dispose);
      await expectLater(
        publisher.publish(hito: hito, photos: photos, voice: voice),
        throwsA(isA<TimeoutException>()),
      );
      expect(publisher.failureMessage, contains('10 de 10'));
      expect(
        publisher.failureMessage,
        contains('No pudimos confirmar si se guardó la nota de voz.'),
      );
      expect(publisher.failureMessage, isNot(contains('fotos restantes')));
      p.voiceFails = false;
      await publisher.publish(hito: hito, photos: photos, voice: voice);
      expect(publisher.completed, isTrue);
      expect(p.creates, 1);
      expect(sent, 10);
      expect(p.voiceCalls, 2);
    },
  );

  test('100 percent transmitted is not counted as a server receipt', () async {
    final gate = Completer<http.StreamedResponse>();
    final sent = Completer<void>();
    final p = provider((_, __) {
      sent.complete();
      return gate.future;
    });
    final publisher = HitoPublisher(p);
    addTearDown(publisher.dispose);
    final pending = publisher.publish(
      hito: hito,
      photos: photos.take(1).toList(),
    );
    await sent.future;
    expect(publisher.progress.fraction, 1);
    expect(publisher.confirmedPhotos, 0);
    expect(publisher.completed, isFalse);
    gate.complete(response(200));
    await pending;
    expect(publisher.confirmedPhotos, 1);
    expect(publisher.completed, isTrue);
  });
}
