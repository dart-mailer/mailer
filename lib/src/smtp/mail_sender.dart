import 'dart:async';
import 'dart:io';

import 'package:logging/logging.dart';
import 'validator.dart';

import '../../mailer.dart';
import '../../smtp_server.dart';
import 'connection.dart';
import 'smtp_client.dart' as client;

final Logger _logger = Logger('mailer_sender');
final _controlCharacters = RegExp(r'[\x00-\x1F\x7F-\x9F\u2028\u2029]');

class _MailSendTask {
  // If [message] is `null` close connection.
  Message? message;
  bool allowRejectedRecipients = false;
  // if `null` connection close was successful.
  late Completer<SendReport?> completer;
}

bool _isConnectionLost(Object error) => switch (error) {
  IOException() || TimeoutException() => true,
  // rfc5321 3.8: The server sends 421 before it closes the connection.
  SmtpClientCommunicationException(:final responseCode) =>
    responseCode == null || responseCode == '421',
  _ => false,
};

/// Sends messages one after another on the same connection.
///
/// If the server has closed the connection in the meantime, e.g. because it was
/// idle, the next message is sent on a new one.
class PersistentConnection {
  Connection? _connection;
  Future<void>? _closing;

  final mailSendTasksController = StreamController<_MailSendTask>();
  Stream<_MailSendTask> get _mailSendTasks => mailSendTasksController.stream;

  PersistentConnection(SmtpServer smtpServer, {Duration? timeout}) {
    _mailSendTasks
        .asyncMap<void>((_MailSendTask task) async {
          _logger.finer('New mail sending task.  ${task.message?.subject}');
          try {
            if (task.message == null) {
              // Close connection.
              if (_connection != null) {
                await client.close(_connection);
                _connection = null;
              }
              task.completer.complete(null);
              return;
            }

            var report = await _sendOrReconnect(task, smtpServer, timeout);
            task.completer.complete(report);
          } catch (e, stackTrace) {
            final failedConnection = _connection;
            _connection = null;
            await failedConnection?.abort();
            _logger.fine('Completing with error: $e');
            task.completer.completeError(e, stackTrace);
          }
        })
        .listen((_) {});
  }

  /// If the server rejects a recipient, nobody receives the message and an
  /// exception is thrown. Set [allowRejectedRecipients] to send it to the others.
  /// [SendReport.rejectedRecipients] then contains the rejected ones. If all
  /// recipients are rejected, an exception is thrown in any case.
  ///
  /// Throws following exceptions:
  /// [SmtpClientAuthenticationException],
  /// [SmtpUnsecureException],
  /// [SmtpClientCommunicationException],
  /// [SocketException]     // Connection dropped
  /// [SmtpMessageValidationException]
  /// [StateError]          // [close] has already been called
  /// Please report other exceptions you encounter.
  Future<SendReport> send(Message message, {bool allowRejectedRecipients = false}) async {
    _validate(message);
    // The queue is still processed while we are closing. A message which is
    // added now would open a new connection, which is never closed.
    if (_closing != null) throw StateError('PersistentConnection is closed');
    _logger.finer('Adding message to mailSendQueue');
    var mailTask =
        _MailSendTask()
          ..message = message
          ..allowRejectedRecipients = allowRejectedRecipients
          ..completer = Completer();
    mailSendTasksController.add(mailTask);
    return await mailTask.completer.future
    // `null` is only a valid return value for connection close messages.
    .then((value) => ArgumentError.checkNotNull(value));
  }

  /// Closes the connection after all queued messages have been sent.
  ///
  /// Calling this function again returns the same future.
  ///
  /// Throws following exceptions:
  /// [SmtpClientAuthenticationException],
  /// [SmtpUnsecureException],
  /// [SmtpClientCommunicationException],
  /// [SocketException]
  /// Please report other exceptions you encounter.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _logger.finer('Adding "close"-message to mailSendQueue');
    var closeTask = _MailSendTask()..completer = Completer();
    mailSendTasksController.add(closeTask);
    try {
      await closeTask.completer.future;
    } finally {
      await mailSendTasksController.close();
    }
  }

  /// Sends the message of [task] on the open connection, or on a new one if there is none.
  ///
  /// Servers close idle connections. We only notice this when we use the
  /// connection again, and then send the message on a new connection. This is
  /// only done if the server hasn't accepted the first command (`MAIL FROM`).
  /// Later the message might already have been sent.
  Future<SendReport> _sendOrReconnect(
    _MailSendTask task,
    SmtpServer smtpServer,
    Duration? timeout,
  ) async {
    final message = task.message!;
    final reused = _connection;
    if (reused != null) {
      try {
        return await _send(message, reused, timeout, task.allowRejectedRecipients);
      } catch (e) {
        if (reused.transactionStarted || !_isConnectionLost(e)) rethrow;
        _logger.fine('Reconnecting, because the connection was closed: $e');
        _connection = null;
        await reused.abort();
      }
    }
    final connection = _connection = await client.connect(smtpServer, timeout);
    return _send(message, connection, timeout, task.allowRejectedRecipients);
  }
}

/// Throws following exceptions:
/// [SmtpClientAuthenticationException],
/// [SmtpClientCommunicationException],
/// [SocketException]
/// [SmtpMessageValidationException]
/// Please report other exceptions you encounter.
///
/// If the server rejects a recipient, nobody receives the message and an
/// exception is thrown. Set [allowRejectedRecipients] to send it to the others.
/// [SendReport.rejectedRecipients] then contains the rejected ones. If all
/// recipients are rejected, an exception is thrown in any case.
Future<SendReport> send(
  Message message,
  SmtpServer smtpServer, {
  Duration? timeout,
  bool allowRejectedRecipients = false,
}) async {
  _validate(message);
  final connection = await client.connect(smtpServer, timeout);
  final SendReport sendReport;
  try {
    sendReport = await _send(message, connection, timeout, allowRejectedRecipients);
  } on MailerException {
    // The server rejected a command, but still accepts others: send QUIT.
    await client.close(connection);
    rethrow;
  } catch (_) {
    // We might have failed inside the message data, where QUIT would become
    // part of the message.
    await connection.abort();
    rethrow;
  }
  await client.close(connection);
  return sendReport;
}

/// Convenience method for testing SmtpServer configuration.
///
/// Throws following exceptions if the configuration is incorrect or there is
/// no internet connection:
/// [SmtpClientAuthenticationException],
/// [SmtpClientCommunicationException],
/// [SocketException]
/// others
Future<void> checkCredentials(SmtpServer smtpServer, {Duration? timeout}) async {
  var connection = await client.connect(smtpServer, timeout);
  await client.close(connection);
}

/// [SmtpMessageValidationException]
void _validate(Message message) {
  var validationProblems = validate(message);
  if (validationProblems.isNotEmpty) {
    // The rejected values are part of the messages. Don't let them forge log
    // entries.
    final problems = validationProblems.map((p) => p.msg).join('|');
    _logger.severe(
      'Message validation error: ${problems.replaceAll(_controlCharacters, '\uFFFD')}',
    );
    throw SmtpMessageValidationException('Invalid message.', validationProblems);
  }
}

/// Connection [connection] must already be connected.
/// Throws following exceptions:
/// [SmtpClientCommunicationException],
/// [SocketException]
/// Please report other exceptions you encounter.
Future<SendReport> _send(
  Message message,
  Connection connection,
  Duration? timeout,
  bool allowRejectedRecipients,
) async {
  final messageSendStart = DateTime.now();
  DateTime messageSendEnd;
  final List<RejectedRecipient> rejected;
  try {
    rejected = await client.sendSingleMessage(
      message,
      connection,
      timeout,
      allowRejectedRecipients: allowRejectedRecipients,
    );
    messageSendEnd = DateTime.now();
  } catch (e) {
    _logger.warning('Could not send mail.', e);
    rethrow;
  }
  // If sending the message was successful we had to open a connection and
  // `connection.connectionOpenStart` can no longer be null.
  return SendReport(
    message,
    connection.connectionOpenStart!,
    messageSendStart,
    messageSendEnd,
    rejectedRecipients: rejected,
  );
}
