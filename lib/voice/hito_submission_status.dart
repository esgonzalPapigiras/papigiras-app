class HitoSubmissionStatus {
  const HitoSubmissionStatus(
    this.state,
    this.hitoId,
    this.photoHashes,
    this.audioHash,
  );
  final String state;
  final int? hitoId;
  final Set<String> photoHashes;
  final String? audioHash;
  factory HitoSubmissionStatus.fromJson(Map<String, dynamic> json) {
    final state = json['state'];
    final id = json['hitoId'];
    final photos = json['photoHashes'];
    final audio = json['audioHash'];
    final hash = RegExp(r'^[0-9a-f]{64}$');
    if (!const ['not_started', 'saved', 'deleted'].contains(state) ||
        photos is! List ||
        photos.any((p) => p is! String || !hash.hasMatch(p)) ||
        (audio != null && (audio is! String || !hash.hasMatch(audio))) ||
        (state != 'not_started' && (id is! int || id <= 0)) ||
        (state == 'not_started' && id != null)) {
      throw const FormatException('Estado de envío inválido.');
    }
    return HitoSubmissionStatus(
      state as String,
      id as int?,
      photos.cast<String>().toSet(),
      audio as String?,
    );
  }
}
