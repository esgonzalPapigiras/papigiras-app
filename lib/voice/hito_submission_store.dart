import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import '../dto/requestHito.dart';
import '../lab/media.dart';
import 'voice_note_draft.dart';

class HitoSubmissionDraft {
  HitoSubmissionDraft(this.directory, this.data);
  final Directory directory;
  final Map<String, dynamic> data;
  String get id => data['id'] as String;
  RequestHito get request =>
      RequestHito.fromJson(Map<String, dynamic>.from(data['request'] as Map));
  List<String> get hashes => (data['hashes'] as List).cast<String>();
  Set<String> get expectedHashes => hashes.toSet();
  List<XFile> get photos => List.generate(
    hashes.length,
    (i) => XFile('${directory.path}/photo-$i.jpg'),
  );
  String? get audioHash => data['audioHash'] as String?;
  VoiceNoteDraft? get voice => audioHash == null
      ? null
      : VoiceNoteDraft(
          file: XFile('${directory.path}/voice.wav'),
          duration: Duration(milliseconds: data['voiceDurationMs'] as int),
          byteLength: data['voiceBytes'] as int,
        );
}

/// Private on-device journal. Tokens are never stored here. A complete journal
/// is committed before the first mutation can reach the server.
class HitoSubmissionStore {
  HitoSubmissionStore(
    this.coordinatorId,
    this.tourId, {
    Future<Directory> Function()? root,
    Future<Uint8List> Function(XFile)? prepare,
  }) : root = root ?? getApplicationSupportDirectory,
       prepare = prepare ?? LabMedia.compressHitoForUpload;
  final int coordinatorId, tourId;
  final Future<Directory> Function() root;
  final Future<Uint8List> Function(XFile) prepare;
  Future<Directory> directory() async {
    if (coordinatorId <= 0 || tourId <= 0)
      throw StateError('Cuenta o gira inválida.');
    return Directory(
      '${(await root()).path}/hito-pending-$coordinatorId-$tourId',
    );
  }

  Future<HitoSubmissionDraft?> load() async {
    final dir = await directory();
    final manifest = File('${dir.path}/manifest.json');
    if (!await manifest.exists()) return null;
    final data =
        jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
    if (data['coordinatorId'] != coordinatorId ||
        data['tourId'] != tourId ||
        data['version'] != 1 ||
        data['id'] is! String ||
        !RegExp(r'^[0-9a-f-]{36}$').hasMatch(data['id'] as String)) {
      throw const FormatException(
        'El envío pendiente no pertenece a esta cuenta.',
      );
    }
    return HitoSubmissionDraft(dir, data);
  }

  Future<HitoSubmissionDraft> save(
    RequestHito request,
    List<XFile> photos,
    VoiceNoteDraft? voice,
  ) async {
    final existing = await load();
    if (existing != null) {
      if (jsonEncode(existing.request.toJson()) !=
          jsonEncode(request.toJson())) {
        throw StateError(
          'Hay un hito pendiente para esta gira. Continúa ese envío antes de crear otro.',
        );
      }
      return existing;
    }
    if (request.idTour != tourId) throw StateError('La gira del envío cambió.');
    final dir = await directory();
    await dir.create(recursive: true);
    final hashes = <String>[];
    for (var i = 0; i < photos.length; i++) {
      final bytes = await prepare(photos[i]);
      if (bytes.isEmpty)
        throw const FormatException('No se pudo preparar una foto.');
      await File('${dir.path}/photo-$i.jpg').writeAsBytes(bytes, flush: true);
      hashes.add(sha256.convert(bytes).toString());
    }
    String? audioHash;
    if (voice != null) {
      final bytes = await voice.file.readAsBytes();
      if (bytes.length > 2097152 || bytes.length < 44)
        throw const FormatException('Nota de voz inválida.');
      await File('${dir.path}/voice.wav').writeAsBytes(bytes, flush: true);
      audioHash = sha256.convert(bytes).toString();
    }
    final random = Random.secure();
    final bytes = List.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final id =
        '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
    final data = <String, dynamic>{
      'version': 1,
      'id': id,
      'coordinatorId': coordinatorId,
      'tourId': tourId,
      'request': request.toJson(),
      'hashes': hashes,
      'audioHash': audioHash,
      'voiceDurationMs': voice?.duration.inMilliseconds,
      'voiceBytes': voice?.byteLength,
    };
    final temp = File('${dir.path}/manifest.tmp');
    await temp.writeAsString(jsonEncode(data), flush: true);
    await temp.rename('${dir.path}/manifest.json');
    return HitoSubmissionDraft(dir, data);
  }

  Future<void> clear() async {
    final dir = await directory();
    // directory() is derived only from validated numeric owner/tour IDs.
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}
