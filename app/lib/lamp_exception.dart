class LampException implements Exception {
  const LampException(
    this.message, {
    this.status,
    this.invalidCredentials = false,
  });
  final String message;
  final int? status;
  final bool invalidCredentials;
  bool get sessionExpired => status == 401 && !invalidCredentials;
}
