import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import '../lab/api_http.dart';
import '../lab/media.dart';
import '../lab/session.dart';
import 'hito_publish_progress.dart';

/// One bounded request per photo. Retries reuse the exact compressed bytes:
/// the backend deduplicates by hito + SHA-256, including lost confirmations.
class HitoPhotoUploader {
  HitoPhotoUploader(
    this.client, {
    Future<Uint8List> Function(XFile)? prepare,
    Future<void> Function(Duration)? delay,
  }) : prepare = prepare ?? LabMedia.compressHitoForUpload,
       delay = delay ?? Future<void>.delayed;

  final LabApiClient client;
  final Future<Uint8List> Function(XFile) prepare;
  final Future<void> Function(Duration) delay;

  Future<void> upload({
    required int hitoId,
    required String tourId,
    required List<XFile> photos,
    required String? token,
    void Function(HitoPublishProgress)? onProgress,
  }) async {
    final generation = LabSession.generation;
    void requireSession() {
      if (generation != LabSession.generation) {
        throw const LabApiException(401);
      }
    }

    for (var index = 0; index < photos.length; index++) {
      requireSession();
      onProgress?.call(
        HitoPublishProgress(
          'Preparando foto ${index + 1} de ${photos.length}…',
        ),
      );
      // Do not recompress on retry or retain all ten images in memory.
      final bytes = await prepare(photos[index]);
      for (var attempt = 0; ; attempt++) {
        requireSession();
        final request =
            _PhotoRequest(
                LabApi.uri('/app/services/create-hito/fotos'),
                (sent, total) => onProgress?.call(
                  HitoPublishProgress(
                    sent == total
                        ? 'Confirmando foto ${index + 1} de ${photos.length}…'
                        : 'Cargando foto ${index + 1} de ${photos.length}…',
                    fraction: (index + sent / total) / photos.length,
                  ),
                ),
              )
              ..fields['hitoId'] = '$hitoId'
              ..fields['tourId'] = tourId
              ..files.add(
                http.MultipartFile.fromBytes(
                  'images',
                  bytes,
                  filename: '${photos[index].name.split('.').first}.jpg',
                ),
              );
        if (token != null) request.headers['Authorization'] = token;
        try {
          final response = await client.send(
            request,
            preserveTransportErrors: true,
          );
          await response.stream.drain<void>();
          break;
        } catch (error) {
          if (attempt >= 2 || !_temporary(error)) rethrow;
          requireSession();
          onProgress?.call(
            HitoPublishProgress(
              'Reintentando foto ${index + 1} de ${photos.length}…',
              fraction: index / photos.length,
            ),
          );
          await delay(Duration(seconds: attempt + 1));
        }
      }
    }
  }

  static bool _temporary(Object error) {
    if (error is LabApiException) {
      return error.statusCode == 408 ||
          error.statusCode == 429 ||
          error.statusCode >= 500 && error.statusCode <= 599;
    }
    // A response body can also fail after the server has stored the photo.
    return error is SocketException ||
        error is TimeoutException ||
        error is http.ClientException;
  }
}

class _PhotoRequest extends http.MultipartRequest {
  _PhotoRequest(Uri url, this.progress) : super('POST', url);
  final void Function(int, int) progress;

  @override
  http.ByteStream finalize() {
    final total = contentLength;
    final stream = super.finalize();
    var sent = 0;
    progress(0, total);
    return http.ByteStream(
      stream.map((chunk) {
        sent += chunk.length;
        progress(sent, total);
        return chunk;
      }),
    );
  }
}
