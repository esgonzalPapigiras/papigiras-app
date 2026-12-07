import 'dart:async';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import '../dto/requestHito.dart';
import '../lab/api_http.dart';
import '../lab/media.dart';
import '../lab/session.dart';
import '../provider/coordinatorProvider.dart';
import 'hito_publish_progress.dart';
import 'hito_submission_status.dart';
import 'hito_submission_store.dart';
import 'voice_note_draft.dart';

abstract class HitoSubmissionApi {
  Future<void> ensureSession();
  Future<HitoSubmissionStatus> status(String id, int tour);
  Future<void> create(String id, RequestHito request);
  Future<void> photo(int hito, int tour, XFile file);
  Future<void> voice(int hito, int tour, VoiceNoteDraft voice);
}

class ProviderHitoSubmissionApi implements HitoSubmissionApi {
  ProviderHitoSubmissionApi(this.provider, this.coordinatorId);
  final CoordinatorProviders provider;
  final int coordinatorId;
  @override
  Future<void> ensureSession() async {
    if (!await provider.hasHitoSession(coordinatorId))
      throw const LabApiException(401);
  }

  @override
  Future<HitoSubmissionStatus> status(String id, int tour) =>
      provider.hitoSubmissionStatus(id, tour);
  @override
  Future<void> create(String id, RequestHito request) async {
    await provider.createHitoSubmission(id, request);
  }

  @override
  Future<void> photo(int hito, int tour, XFile file) =>
      provider.uploadPreparedHitoPhoto(hito, tour, file);
  @override
  Future<void> voice(int hito, int tour, VoiceNoteDraft voice) async {
    await provider.addHitoVoice(hito, tour, voice);
  }
}

class PendingHitoVerification implements Exception {
  const PendingHitoVerification();
}

class StoppedHitoSubmission implements Exception {
  const StoppedHitoSubmission(this.message);
  final String message;
}

/// Every retry first reads the committed server receipt. The on-device journal
/// keeps UUID and exact file bytes stable across lost responses and app restarts.
class VerifiedHitoUpload {
  VerifiedHitoUpload(
    this.api,
    this.store, {
    Future<void> Function(Duration)? delay,
  }) : delay = delay ?? Future<void>.delayed;
  final HitoSubmissionApi api;
  final HitoSubmissionStore store;
  final Future<void> Function(Duration) delay;
  HitoSubmissionDraft? draft;
  HitoSubmissionStatus? state;
  bool retryPending = false, finished = false, _running = false;
  String? stoppedMessage;
  bool get pending => draft != null && !finished;
  int get totalPhotos => draft?.expectedHashes.length ?? 0;
  int get savedPhotos =>
      draft?.expectedHashes
          .where((h) => state?.photoHashes.contains(h) ?? false)
          .length ??
      0;
  String get message {
    if (stoppedMessage != null) return stoppedMessage!;
    final saved = state?.state == 'saved';
    return '${saved ? 'El hito está guardado.\nFotos guardadas: $savedPhotos de $totalPhotos.\n' : ''}'
        'Envío pendiente. Conservamos los archivos en este teléfono. '
        '${retryPending ? 'La app volverá a verificar y enviará solo lo que falte. Mantén esta pantalla abierta.' : 'Puedes verificar y continuar este mismo envío.'}';
  }

  Future<HitoSubmissionDraft?> restore() async {
    draft = await store.load();
    retryPending = draft != null;
    return draft;
  }

  Future<void> discard() async {
    await store.clear();
    draft = null;
    retryPending = false;
  }

  static bool temporary(Object e) =>
      e is PendingHitoVerification ||
      e is SocketException ||
      e is TimeoutException ||
      e is http.ClientException ||
      (e is LabApiException &&
          (e.statusCode == 408 || e.statusCode == 429 || e.statusCode >= 500));

  Future<void> run({
    required RequestHito hito,
    required List<XFile> photos,
    VoiceNoteDraft? voice,
    void Function(HitoPublishProgress)? onProgress,
    void Function()? onState,
  }) async {
    if (_running || finished) return;
    _running = true;
    retryPending = false;
    stoppedMessage = null;
    final generation = LabSession.generation;
    Future<void> check() async {
      if (generation != LabSession.generation) throw const LabApiException(401);
      await api.ensureSession();
    }

    try {
      await check();
      onProgress?.call(
        const HitoPublishProgress('Guardando el envío en este teléfono…'),
      );
      draft = await store.save(hito, photos, voice);
      onState?.call();
      Future<HitoSubmissionStatus> refresh() async {
        await check();
        onProgress?.call(
          HitoPublishProgress(
            'Verificando lo guardado en el servidor…',
            confirmedPhotos: savedPhotos,
          ),
        );
        final result = await api.status(draft!.id, hito.idTour);
        await check();
        state = result;
        onState?.call();
        if (result.state == 'deleted')
          throw const StoppedHitoSubmission(
            'Este hito fue eliminado. No volveremos a crearlo ni a enviar sus archivos.',
          );
        onProgress?.call(
          HitoPublishProgress(
            'Fotos guardadas: $savedPhotos de $totalPhotos',
            confirmedPhotos: savedPhotos,
          ),
        );
        return result;
      }

      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          var status = await refresh();
          if (status.state == 'not_started') {
            Object? error;
            try {
              await check();
              await api.create(draft!.id, hito);
            } catch (e) {
              error = e;
            }
            status = await refresh();
            if (status.state != 'saved') {
              if (error != null && !temporary(error)) throw error;
              throw const PendingHitoVerification();
            }
          }
          final files = draft!.photos;
          for (var i = 0; i < files.length; i++) {
            final hash = draft!.hashes[i];
            if (status.photoHashes.contains(hash)) continue;
            await check();
            if (sha256.convert(await files[i].readAsBytes()).toString() != hash)
              throw const StoppedHitoSubmission(
                'Una foto pendiente cambió o está dañada. No se enviará otro archivo en su lugar.',
              );
            onProgress?.call(
              HitoPublishProgress(
                'Enviando foto pendiente…',
                confirmedPhotos: savedPhotos,
              ),
            );
            Object? error;
            try {
              await check();
              await api.photo(status.hitoId!, hito.idTour, files[i]);
            } catch (e) {
              error = e;
            }
            status = await refresh();
            if (!status.photoHashes.contains(hash)) {
              if (error != null && !temporary(error)) throw error;
              throw const PendingHitoVerification();
            }
          }
          if (draft!.audioHash != null &&
              status.audioHash != draft!.audioHash) {
            if (status.audioHash != null)
              throw const StoppedHitoSubmission(
                'Este hito ya tiene otra nota de voz. No la reemplazaremos automáticamente.',
              );
            final note = draft!.voice!;
            if (sha256.convert(await note.file.readAsBytes()).toString() !=
                draft!.audioHash)
              throw const StoppedHitoSubmission(
                'La nota de voz pendiente cambió o está dañada.',
              );
            Object? error;
            try {
              await check();
              await api.voice(status.hitoId!, hito.idTour, note);
            } catch (e) {
              error = e;
            }
            status = await refresh();
            if (status.audioHash != draft!.audioHash) {
              if (error != null && !temporary(error)) throw error;
              throw const PendingHitoVerification();
            }
          }
          status = await refresh();
          if (status.state != 'saved' ||
              !status.photoHashes.containsAll(draft!.expectedHashes) ||
              (draft!.audioHash != null &&
                  status.audioHash != draft!.audioHash))
            throw const PendingHitoVerification();
          finished = true;
          retryPending = false;
          // A cleanup failure cannot change a verified server result. A retained
          // journal is safe: its next run only verifies already-saved hashes.
          try {
            await store.clear();
          } catch (_) {}
          onState?.call();
          return;
        } catch (e) {
          if (!temporary(e)) rethrow;
          if (attempt == 2) {
            retryPending = true;
            throw const PendingHitoVerification();
          }
          onProgress?.call(
            HitoPublishProgress(
              'Reconectando para verificar el envío…',
              confirmedPhotos: savedPhotos,
            ),
          );
          await delay(Duration(seconds: attempt + 1));
        }
      }
    } on StoppedHitoSubmission catch (e) {
      stoppedMessage = e.message;
      rethrow;
    } on LabApiException catch (e) {
      if (e.statusCode == 404)
        stoppedMessage =
            'El servidor necesita la actualización de envíos. Conservamos este envío en el teléfono; no se creará por otra ruta.';
      rethrow;
    } on FormatException {
      stoppedMessage =
          'El envío no pudo verificarse porque los datos recibidos no son válidos. Conservamos los archivos en el teléfono.';
      rethrow;
    } finally {
      _running = false;
    }
  }
}
