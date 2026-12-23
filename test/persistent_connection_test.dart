import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mailer/mailer.dart';
import 'package:mailer/smtp_server.dart';
import 'package:test/test.dart';

/// The answer to a command. `null`: no answer.
typedef _Respond = String? Function(String line, int connection, int message);

void main() {
  late ServerSocket listener;
  late PersistentConnection connection;
  final peers = <Socket>[];
  final closed = <Socket>{};
  var accepted = 0;

  Message message() =>
      Message()
        ..from = 'sender@example.com'
        ..recipients.add('recipient@example.com')
        ..text = 'hello'
        // Can only be read once.
        ..attachments.add(StreamAttachment(Stream.value([1, 2, 3]), 'a/b'));

  /// [respond] can replace the default answers.
  Future<void> start([_Respond? respond]) async {
    accepted = 0;
    listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    listener.listen((peer) {
      peers.add(peer);
      final number = peers.length;
      var messages = 1;
      peer.done.ignore();
      peer.write('220 ready\r\n');
      utf8.decoder.bind(peer).transform(const LineSplitter()).listen((line) {
        String? answer;
        if (line.startsWith('EHLO')) answer = '250 localhost';
        if (line.startsWith('MAIL') || line.startsWith('RCPT') || line == '.') answer = '250 OK';
        if (line == 'DATA') answer = '354 ready';
        if (closed.contains(peer)) return;
        if (respond != null && answer != null) {
          final replacement = respond(line, number, messages);
          if (replacement == null) return;
          if (replacement.isNotEmpty) answer = replacement;
        }
        if (line == '.') {
          accepted++;
          messages++;
        }
        if (answer == 'close') {
          peer.destroy();
        } else if (answer != null) {
          peer.write('$answer\r\n');
        }
      }, onError: (_) {});
    });
    connection = PersistentConnection(
      SmtpServer('127.0.0.1', port: listener.port, allowInsecure: true),
      timeout: const Duration(milliseconds: 500),
    );
  }

  Future<void> pause() => Future<void>.delayed(const Duration(milliseconds: 50));

  tearDown(() async {
    await connection.close();
    for (final peer in peers) {
      peer.destroy();
    }
    peers.clear();
    await listener.close();
  });

  final idle = <String, FutureOr<void> Function(Socket)>{
    'closes': (peer) => peer.close(),
    'destroys': (peer) => peer.destroy(),
    'sends 421 and closes': (peer) {
      peer.write('421 idle timeout\r\n');
      return peer.close();
    },
    'sends 421 on': (peer) => peer.write('421 idle timeout\r\n'),
  };
  idle.forEach((name, action) {
    test('reconnects if the server $name the idle connection', () async {
      await start();
      await connection.send(message());
      if (name != 'sends 421 on') closed.add(peers.single);
      await action(peers.single);
      await pause();
      expect(await connection.send(message()), isA<SendReport>());
      await connection.send(message());
      expect(accepted, 3);
      expect(peers, hasLength(2));
    });
  });

  test('reconnects if the idle connection does not respond', () async {
    await start((line, connection, message) => connection == 1 && message == 2 ? null : '');
    await connection.send(message());
    expect(await connection.send(message()), isA<SendReport>());
    expect(accepted, 2);
    expect(peers, hasLength(2));
  });

  test('does not send again if the connection is lost after MAIL FROM', () async {
    for (final command in ['RCPT', 'DATA', '.']) {
      await start((line, _, message) => message == 2 && line.startsWith(command) ? 'close' : '');
      await connection.send(message());
      await expectLater(connection.send(message()), throwsA(anything), reason: command);
      expect(peers, hasLength(1), reason: command);
      if (command == '.') break;
      await connection.close();
      peers.clear();
      await listener.close();
    }
  });

  test('does not send again if the server rejects MAIL FROM', () async {
    await start((line, _, message) => message == 2 && line.startsWith('MAIL') ? '550 no' : '');
    await connection.send(message());
    await expectLater(
      connection.send(message()),
      throwsA(
        isA<SmtpClientCommunicationException>().having(
          (e) => e.responseCode,
          'responseCode',
          '550',
        ),
      ),
    );
    expect(peers, hasLength(1));
  });

  test('only reconnects once', () async {
    await start(
      (line, connection, message) =>
          line.startsWith('MAIL') && (connection > 1 || message == 2) ? 'close' : '',
    );
    await connection.send(message());
    await expectLater(connection.send(message()), throwsA(anything));
    expect(peers, hasLength(2));
  });
}
