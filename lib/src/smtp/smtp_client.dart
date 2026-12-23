import 'dart:async';
import 'dart:convert' as convert;
import 'dart:io';

import 'package:logging/logging.dart';

import '../../smtp_server.dart';

import '../core/message.dart';
import '../core/send_report.dart';
import 'capabilities.dart';
import 'connection.dart';
import 'exceptions.dart';
import '../mime/mime.dart';
import 'buffering_stream_transformer.dart';
import 'smtp_path.dart';

final _logger = Logger('smtp_client');

/// Returns if ehlo was successful.
Future<bool> _doEhlo(Connection c, String clientName) async {
  var respEhlo = await (c.send('EHLO $clientName', acceptedRespCodes: null));

  if (!(respEhlo == null || respEhlo.responseCode.startsWith('2'))) {
    return false;
  }

  var capabilities = Capabilities.fromResponse(respEhlo!.responseLines);

  if (!capabilities.startTls || c.isSecure) {
    c.capabilities = capabilities;
    return true;
  }

  // Use a secure socket.  Server announced STARTTLS.
  // The server supports TLS and we haven't switched to it yet,
  // so let's do it.
  var tlsResp = await c.send('STARTTLS', acceptedRespCodes: null);
  if (tlsResp == null || !tlsResp.responseCode.startsWith('2')) {
    // Even though server announced STARTTLS, it now chickens out.
    return false;
  }

  // Replace _socket with an encrypted version.
  await c.upgradeConnection();

  // Restart EHLO process.  This time on a secure connection.
  return _doEhlo(c, clientName);
}

Future<void> _doEhloHelo(Connection c, {String? clientName}) async {
  if (clientName == null || clientName.trim().isEmpty) {
    clientName = Platform.localHostname;
  }

  final ehloSuccessful = await _doEhlo(c, clientName);

  if (ehloSuccessful) {
    return;
  }

  // EHLO not accepted.  Let's try HELO.
  await c.send('HELO $clientName');
  c.capabilities = Capabilities();
}

Future<ServerResponse> _doAuthLogin(Connection c) async {
  var username = c.server.username!;
  var password = c.server.password!;

  await c.send('AUTH LOGIN', acceptedRespCodes: ['334']);
  await c.send(_encodeCredential(username), acceptedRespCodes: ['334'], private: true);
  var loginResp = await c.send(_encodeCredential(password), acceptedRespCodes: [], private: true);

  return loginResp!;
}

// AUTH LOGIN doesn't define a charset. Use UTF-8, like AUTH PLAIN (rfc4616).
String _encodeCredential(String value) => convert.base64.encode(convert.utf8.encode(value));

Future<ServerResponse> _doAuthPlain(Connection c) async {
  var digest = _getPlainDigest(c.server.username!, c.server.password!);

  await c.send('AUTH PLAIN', acceptedRespCodes: ['334']);
  var loginResp = await c.send(digest, acceptedRespCodes: [], private: true);

  return loginResp!;
}

String _getPlainDigest(String username, String password) {
  var u = convert.utf8.encode(username);
  var p = convert.utf8.encode(password);
  var a = <int>[0];
  a.addAll(u);
  a.add(0);
  a.addAll(p);
  return convert.base64.encoder.convert(a);
}

Future<ServerResponse> _doAuthXoauth2(Connection c) async {
  var token = c.server.xoauth2Token;

  // See https://developers.google.com/gmail/imap/xoauth2-protocol
  final loginResp = await c.send('AUTH XOAUTH2 $token', acceptedRespCodes: [], private: true);
  return loginResp!;
}

Future<void> _doAuthentication(Connection c) async {
  ServerResponse? loginResp;

  if (c.server.username != null && c.server.password != null) {
    if (c.capabilities.authLogin) {
      loginResp = await _doAuthLogin(c);
    } else if (c.capabilities.authPlain) {
      loginResp = await _doAuthPlain(c);
    } else {
      throw SmtpClientCommunicationException(
        'The server does not support LOGIN or PLAIN authentication method.',
      );
    }
  } else if (c.server.xoauth2Token != null) {
    if (c.capabilities.authXoauth2) {
      loginResp = await _doAuthXoauth2(c);
    } else {
      throw SmtpClientCommunicationException(
        'The server does not support XOAUTH2 authentication method.',
      );
    }
  }

  if (loginResp != null && !loginResp.responseCode.startsWith('2')) {
    throw SmtpClientAuthenticationException(
      'Authentication Failed (code: ${loginResp.responseCode}), response:\n${loginResp.responseLines.map((m) => '< $m').join('\n')}',
    );
  }
}

Future<Connection> connect(SmtpServer smtpServer, Duration? timeout) async {
  final c = Connection(smtpServer, timeout: timeout);

  try {
    await c.connect();

    try {
      // Greeting (Don't send anything.  We first wait for a 2xx message.)
      await c.send('');
    } on TimeoutException {
      if (!c.isSecure) {
        throw SmtpNoGreetingException('Timed out while waiting for greeting (try ssl).');
      } else {
        throw SmtpNoGreetingException('Timed out while waiting for greeting.');
      }
    }

    // EHLO / HELO
    await _doEhloHelo(c);

    c.verifySecuredConnection();

    // Authenticate
    await _doAuthentication(c);
    return c;
  } catch (_) {
    await c.abort();
    rethrow;
  }
}

/// Sends QUIT and closes the connection.
///
/// Never throws: When we get here the server has already accepted or rejected
/// the message, and a connection which can't be closed cleanly (e.g. because
/// the server closed it first) doesn't change that.
Future<void> close(Connection? connection) async {
  if (connection == null) {
    return;
  }
  try {
    await connection.send('QUIT', waitForResponse: false);
    await connection.close().timeout(connection.timeout);
  } catch (e) {
    _logger.fine('Ignoring error while closing the connection: $e');
    await connection.abort();
  }
}

/// Connection [c] must have been opened before.
/// The message should be validated before passing it to this function.
/// This function does not close the connection [c].
///
/// If [allowRejectedRecipients] is true and the server only rejects some
/// recipients, the message is sent to the others, and the rejected ones are
/// returned. Otherwise an exception is thrown.
///
/// Throws following exceptions:
/// [SmtpClientAuthenticationException],
/// [SmtpClientCommunicationException],
/// [SmtpUnsecureException],
/// [SocketException],
Future<List<RejectedRecipient>> sendSingleMessage(
  Message? message,
  Connection c,
  Duration? timeout, {
  bool allowRejectedRecipients = false,
}) async {
  var irMessage = MimeMessage(message);
  // Validate every path before issuing even the first envelope command.
  final envelopeFrom = smtpPath(irMessage.envelopeFrom, allowNull: true);
  final envelopeTos = irMessage.envelopeTos.map((address) => smtpPath(address!)).toList();

  // Only use extensions which can't break delivery further down the route.
  // A relay can't forward SMTPUTF8 or BINARYMIME messages to servers that
  // don't support these extensions, and bounces them.
  var capabilities = c.capabilities.restrict(
    smtpUtf8: irMessage.requiresSmtpUtf8,
    binaryMime: c.server.useBinaryMime,
  );

  // Tell the server the envelope from address (might be different to the
  // 'From: ' header!)
  var smtpUtf8 = capabilities.smtpUtf8;
  var binaryMime = capabilities.binaryMime && capabilities.chunking;
  c.transactionStarted = false;
  await c.send(
    'MAIL FROM:$envelopeFrom${smtpUtf8 ? ' SMTPUTF8' : ''}'
    '${binaryMime ? ' BODY=BINARYMIME' : ''}',
  );
  c.transactionStarted = true;

  // Give the server all recipients.
  final rejected = <RejectedRecipient>[];
  for (final path in envelopeTos) {
    final response =
        (await c.send(
          'RCPT TO:$path',
          acceptedRespCodes: allowRejectedRecipients ? null : const ['2'],
        ))!;
    if (response.responseCode.startsWith('2')) continue;

    final recipient = RejectedRecipient(
      path.substring(1, path.length - 1),
      response.responseCode,
      response.responseLines.join('\n'),
    );
    // rfc5321 3.8: The server is closing the connection.
    if (response.responseCode == '421') {
      throw SmtpClientCommunicationException(
        'The server closed the connection:\n$recipient',
        responseCode: response.responseCode,
      );
    }
    _logger.warning('The server rejected a recipient: $recipient');
    rejected.add(recipient);
  }
  if (rejected.length == envelopeTos.length) {
    throw SmtpClientCommunicationException(
      'The server rejected all recipients:\n${rejected.join('\n')}',
    );
  }

  // Finally send the actual mail.
  if (capabilities.chunking) {
    // STREAMING via BDAT
    await for (var chunk in irMessage
        .data(capabilities)
        .transform(BufferingStreamTransformer(64 * 1024))) {
      await c.send('BDAT ${chunk.length}', acceptedRespCodes: [], waitForResponse: false);
      await c.sendStream(Stream.value(chunk));
      await c.send('', acceptedRespCodes: ['2']);
    }
    await c.send('BDAT 0 LAST', acceptedRespCodes: ['2']);
  } else {
    // DATA command
    await c.send('DATA', acceptedRespCodes: ['2', '3']);
    await c.sendStream(irMessage.data(capabilities));
    await c.send('.', acceptedRespCodes: ['2', '3']);
  }
  return rejected;
}
