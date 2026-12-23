import 'message.dart';

/// A recipient which was rejected by the server.
class RejectedRecipient {
  /// The address as it was sent to the server, i.e. with a punycode domain.
  final String address;

  /// The SMTP response code. Codes which start with 4 are temporary failures.
  final String responseCode;

  /// The text of the response.
  final String response;

  const RejectedRecipient(this.address, this.responseCode, this.response);

  @override
  String toString() => '$address: $responseCode $response';
}

class SendReport {
  final Message mail;
  final DateTime connectionOpened;
  final DateTime messageSendingStart;
  final DateTime messageSendingEnd;

  /// The recipients which were rejected by the server. The message was sent to
  /// all others.
  ///
  /// Always empty unless the message was sent with `allowRejectedRecipients`.
  /// Without it, or if all recipients are rejected, sending fails with an
  /// exception instead.
  final List<RejectedRecipient> rejectedRecipients;

  SendReport(
    this.mail,
    this.connectionOpened,
    this.messageSendingStart,
    this.messageSendingEnd, {
    this.rejectedRecipients = const [],
  });

  @override
  String toString() {
    final rejected =
        rejectedRecipients.isEmpty
            ? ''
            : '\nThe server rejected these recipients:\n${rejectedRecipients.join('\n')}';
    return 'Message successfully sent.\n'
        'Connection was opened at: $connectionOpened.\n'
        'Sending the message started at: $messageSendingStart and finished at: $messageSendingEnd.'
        '$rejected';
  }
}
