import 'dart:convert';
import 'dart:io';

import 'package:mailer/mailer.dart';
import 'package:mailer/smtp_server.dart';
import 'package:test/test.dart';

void main() {
  late ServerSocket listener;
  late SmtpServer config;
  final commands = <String>[];

  setUp(() async {
    commands.clear();
    listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    config = SmtpServer('127.0.0.1', port: listener.port, allowInsecure: true);
    listener.listen((peer) {
      peer.done.ignore();
      peer.write('220 ready\r\n');
      utf8.decoder.bind(peer).transform(const LineSplitter()).listen((line) {
        commands.add(line);
        if (line.startsWith('EHLO')) {
          peer.write('250 localhost\r\n');
        } else if (line == 'DATA') {
          peer.write('354 ready\r\n');
        } else if (line.startsWith('RCPT TO:<unknown')) {
          peer.write('550-no such user\r\n550 really\r\n');
        } else if (line.startsWith('RCPT TO:<greylisted')) {
          peer.write('450 try later\r\n');
        } else if (line.startsWith('RCPT TO:<shutdown')) {
          peer.write('421 shutting down\r\n');
        } else if (line.startsWith('MAIL') || line.startsWith('RCPT') || line == '.') {
          peer.write('250 OK\r\n');
        }
      }, onError: (_) {});
    });
  });

  tearDown(() => listener.close());

  Message message(List<String> recipients) =>
      Message()
        ..from = 'sender@example.com'
        ..recipients = recipients
        ..text = 'hello';

  test('by default nobody receives the message if a recipient is rejected', () async {
    final rejected = throwsA(
      isA<SmtpClientCommunicationException>()
          .having((e) => e.responseCode, 'responseCode', '550')
          .having((e) => e.message, 'message', contains('no such user')),
    );
    final m = message(['a@example.com', 'unknown@example.com', 'b@example.com']);

    await expectLater(send(m, config), rejected);
    final connection = PersistentConnection(config);
    await expectLater(connection.send(m), rejected);
    // The flag of one message doesn't affect the next one.
    await connection.send(m, allowRejectedRecipients: true);
    await expectLater(connection.send(m), rejected);
    await connection.close();

    expect(commands.where((c) => c == 'DATA'), hasLength(1));
  });

  test('the message is sent to the accepted recipients', () async {
    final report = await send(
      message(['unknown@müller.example', 'a@example.com', 'greylisted@example.com']),
      config,
      allowRejectedRecipients: true,
    );

    expect(commands, contains('.'));
    expect(commands.where((c) => c.startsWith('RCPT')), hasLength(3));
    expect(report.rejectedRecipients.map((r) => (r.address, r.responseCode, r.response)), [
      ('unknown@xn--mller-kva.example', '550', 'no such user\nreally'),
      ('greylisted@example.com', '450', 'try later'),
    ]);
    expect(report.toString(), contains('greylisted@example.com: 450 try later'));
  });

  test('the report is empty if all recipients are accepted', () async {
    final report = await send(
      message(['a@example.com', 'b@example.com']),
      config,
      allowRejectedRecipients: true,
    );
    expect(report.rejectedRecipients, isEmpty);
    expect(report.toString(), isNot(contains('rejected')));
  });

  test('sending fails if all recipients are rejected', () async {
    await expectLater(
      send(
        message(['unknown@example.com', 'greylisted@example.com']),
        config,
        allowRejectedRecipients: true,
      ),
      throwsA(
        isA<SmtpClientCommunicationException>().having(
          (e) => e.message,
          'message',
          allOf(contains('unknown@example.com: 550'), contains('greylisted@example.com: 450')),
        ),
      ),
    );
    expect(commands, isNot(contains('DATA')));
  });

  test('sending fails if the server closes the connection', () async {
    await expectLater(
      send(
        message(['a@example.com', 'shutdown@example.com']),
        config,
        allowRejectedRecipients: true,
      ),
      throwsA(isA<SmtpClientCommunicationException>()),
    );
    expect(commands, isNot(contains('DATA')));
  });

  test('a PersistentConnection can be used after a recipient was rejected', () async {
    final connection = PersistentConnection(config);
    final first = await connection.send(
      message(['a@example.com', 'unknown@example.com']),
      allowRejectedRecipients: true,
    );
    final second = await connection.send(message(['a@example.com']));
    await connection.close();
    expect(first.rejectedRecipients, hasLength(1));
    expect(second.rejectedRecipients, isEmpty);
    expect(commands.where((c) => c.startsWith('EHLO')), hasLength(1));
  });
}
