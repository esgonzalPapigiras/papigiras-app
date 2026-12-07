class HitoPublishProgress {
  const HitoPublishProgress(
    this.stage, {
    this.fraction,
    this.confirmedPhotos,
    this.photoMayBeSaved = false,
  });
  final String stage;

  /// Bytes handed to transport, never a server receipt.
  final double? fraction;

  /// Count of sequential photo requests acknowledged by the server.
  /// Null means this event does not carry photo receipt information.
  final int? confirmedPhotos;
  final bool photoMayBeSaved;
}
