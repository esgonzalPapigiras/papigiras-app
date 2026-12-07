import 'package:papigiras_app/lab/api_http.dart';
import 'package:flutter/foundation.dart';
import 'package:papigiras_app/dto/requestHito.dart';
import 'package:papigiras_app/lab/media.dart';
import 'package:papigiras_app/provider/coordinatorProvider.dart';
import 'hito_publish_progress.dart';
import 'voice_note_draft.dart';
import 'verified_hito_upload.dart';
export 'hito_publish_progress.dart';

/// One submission owns one created hito. Retrying voice never recreates it.
class HitoPublisher extends ChangeNotifier {
  HitoPublisher(this.provider, {this.verifier});
  final VerifiedHitoUpload? verifier;
  bool get hasPendingSubmission => verifier?.pending ?? false;
  bool get automaticVerificationPending => verifier?.retryPending ?? false;
  final CoordinatorProviders provider;
  bool busy = false;
  bool photosOutcomeUnknown = false;
  bool creationOutcomeUnknown = false;
  bool get requiresReview =>
      verifier == null && (photosOutcomeUnknown || creationOutcomeUnknown);
  int? createdHitoId;
  bool _photosComplete = false;
  bool _voiceComplete = false;
  int confirmedPhotos = 0;
  int _totalPhotos = 0;
  bool _hasPhotoReceipts = false;
  bool _hasVoice = false;
  bool _voiceAttempted = false;

  String get failureMessage {
    if (verifier != null) {
      if (hasPendingSubmission) return verifier!.message;
      return 'No se envió el hito. No se pudo preparar el envío en este teléfono. Tus textos y archivos siguen aquí.';
    }
    if (createdHitoId == null) {
      if (creationOutcomeUnknown) {
        return 'No pudimos confirmar si se guardó el hito. '
            'No se enviaron las fotos ni la nota de voz. '
            'Revisa la bitácora antes de volver a publicarlo para evitar duplicados.';
      }
      return 'No pudimos publicar el hito. No se confirmó su creación y '
          'no se enviaron las fotos ni la nota de voz. '
          'Tus textos y archivos siguen aquí.';
    }
    final parts = <String>['El hito está guardado.'];
    if (_totalPhotos > 0) {
      if (_hasPhotoReceipts || _photosComplete) {
        parts.add(
          'Fotos confirmadas por el servidor: $confirmedPhotos de $_totalPhotos.',
        );
        if (photosOutcomeUnknown) {
          parts.add(
            'No pudimos confirmar si se guardó la foto ${confirmedPhotos + 1}. '
            'Puede haberse guardado aunque no recibimos respuesta.',
          );
          final notSent = _totalPhotos - confirmedPhotos - 1;
          if (notSent > 0)
            parts.add('Las $notSent fotos siguientes no se enviaron.');
        } else if (!_photosComplete) {
          parts.add(
            'No se completó el envío de las ${_totalPhotos - confirmedPhotos} fotos restantes.',
          );
        }
      } else if (photosOutcomeUnknown) {
        parts.add(
          'No pudimos confirmar cuántas fotos se guardaron. '
          'Esto no significa que se hayan perdido todas.',
        );
      } else {
        parts.add('El envío de las fotos no se completó.');
      }
    }
    if (_hasVoice && !_voiceComplete) {
      parts.add(
        _voiceAttempted
            ? 'No pudimos confirmar si se guardó la nota de voz.'
            : 'La nota de voz todavía no se envió.',
      );
    }
    parts.add(
      requiresReview
          ? 'Revisa la bitácora antes de volver a adjuntar archivos. No crees otro hito.'
          : 'Puedes reintentar los archivos pendientes sin crear otro hito.',
    );
    return parts.join('\n');
  }

  bool completed = false;
  bool _disposed = false;
  HitoPublishProgress progress = const HitoPublishProgress('Preparando hito…');
  void _progress(HitoPublishProgress value) {
    progress = value;
    if (!_disposed) notifyListeners();
  }

  Future<void> publish({
    required RequestHito hito,
    required List<XFile> photos,
    VoiceNoteDraft? voice,
  }) async {
    if (busy || completed) return;
    if (verifier != null) {
      busy = true;
      try {
        await verifier!.run(
          hito: hito,
          photos: photos,
          voice: voice,
          onProgress: _progress,
          onState: () {
            if (verifier!.state?.state == 'saved')
              createdHitoId = verifier!.state!.hitoId;
            confirmedPhotos = verifier!.savedPhotos;
            _totalPhotos = verifier!.totalPhotos;
            if (!_disposed) notifyListeners();
          },
        );
        completed = verifier!.finished;
        if (completed)
          _progress(
            HitoPublishProgress(
              'Hito y archivos guardados',
              fraction: 1,
              confirmedPhotos: confirmedPhotos,
            ),
          );
      } finally {
        busy = false;
        if (!_disposed) notifyListeners();
      }
      return;
    }
    if (requiresReview) throw StateError(failureMessage);
    if (voice != null &&
        (voice.duration <= Duration.zero ||
            voice.duration > const Duration(seconds: 60) ||
            voice.byteLength > 2097152)) {
      throw ArgumentError('La nota de voz debe durar hasta 60 segundos.');
    }
    _totalPhotos = photos.length;
    _hasVoice = voice != null;
    busy = true;
    try {
      if (createdHitoId == null) {
        _progress(const HitoPublishProgress('Guardando hito…'));
        try {
          final saved = await provider.addHito(hito);
          if (saved.binnacleDetailId <= 0)
            throw StateError('No se confirmó el hito.');
          createdHitoId = saved.binnacleDetailId;
        } catch (error) {
          // A lost response is not proof that creation failed. Never resend it
          // automatically without a server-side idempotency contract.
          creationOutcomeUnknown =
              error is! LabApiException ||
              error.statusCode < 400 ||
              error.statusCode >= 500 ||
              error.statusCode == 408;
          rethrow;
        }
      }
      if (!_photosComplete && photos.isNotEmpty) {
        var sending = false;
        try {
          await provider.addHitoFoto(
            createdHitoId!,
            hito.idTour.toString(),
            photos,
            onProgress: (value) {
              if (value.fraction != null) sending = true;
              final receipts = value.confirmedPhotos;
              if (receipts != null) {
                _hasPhotoReceipts = true;
                if (receipts > confirmedPhotos) confirmedPhotos = receipts;
                photosOutcomeUnknown =
                    value.photoMayBeSaved && receipts >= confirmedPhotos;
              }
              _progress(value);
            },
          );
          confirmedPhotos = photos.length;
          photosOutcomeUnknown = false;
          _photosComplete = true;
        } catch (error) {
          // An explicit authorization rejection occurs before photo handling.
          // Preserve the known hito ID and permit a later authenticated retry.
          final rejectedAuth =
              error is LabApiException &&
              (error.statusCode == 401 || error.statusCode == 403);
          if (!_hasPhotoReceipts)
            photosOutcomeUnknown = sending && !rejectedAuth;
          rethrow;
        }
      } else {
        _photosComplete = true;
      }
      if (voice != null && !_voiceComplete) {
        _voiceAttempted = true;
        await provider.addHitoVoice(
          createdHitoId!,
          hito.idTour,
          voice,
          onProgress: _progress,
        );
        _voiceComplete = true;
      }
      completed = true;
      _progress(const HitoPublishProgress('Hito publicado', fraction: 1));
    } finally {
      busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
