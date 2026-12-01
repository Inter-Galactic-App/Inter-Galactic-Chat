/// Authority for one physical, managed SQLite attachment.
///
/// The application implements this at its releasable connection boundary. A
/// captured attachment must never be retargeted to a later executor. All
/// methods are synchronous except waiting for a previously admitted write to
/// settle. The native SQLite owner implements the final COMMIT disposition.
abstract interface class ManagedInboundWriterAuthority {
  Object capture();
  bool owns(Object attachment);
  T runWithAttachment<T>(Object attachment, T Function() body);
  void arm(Object attachment);
  void settle(Object attachment);
  void revoke();
  void renew();
  Future<void> waitForSettlement();
}
