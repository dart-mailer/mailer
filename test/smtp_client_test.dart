import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mailer/mailer.dart';
import 'package:mailer/smtp_server.dart';
import 'package:mailer/src/smtp/capabilities.dart';
import 'package:mailer/src/smtp/connection.dart';
import 'package:mailer/src/smtp/smtp_client.dart' as client;
import 'package:test/test.dart';

Message _message() =>
    Message()
      ..from = 'sender@example.com'
      ..recipients.add('recipient@example.com')
      ..text = 'hello';

/// Records commands instead of sending them.
class _RecordingConnection extends Connection {
  final commands = <String>[];

  _RecordingConnection() : super(SmtpServer('localhost')) {
    capabilities = const Capabilities();
  }

  @override
  Future<ServerResponse?> send(
    String command, {
    List<String>? acceptedRespCodes = const ['2'],
    bool waitForResponse = true,
    bool private = false,
  }) async {
    commands.add(command);
    return ServerResponse('250', ['OK']);
  }

  @override
  Future<void> sendStream(Stream<List<int>> stream) => stream.drain<void>();
}

/// SO_LINGER with a timeout of 0: closing the socket resets the connection.
RawSocketOption get _lingerZero =>
    Platform.isMacOS
        ? RawSocketOption(0xffff, 0x80, Uint8List.fromList([1, 0, 0, 0, 0, 0, 0, 0]))
        : RawSocketOption(1, 13, Uint8List.fromList([1, 0, 0, 0, 0, 0, 0, 0]));

/// A loopback smtp server which answers every received line with [respond].
class _ScriptedServer {
  late ServerSocket _listener;
  final _peers = <Socket>[];
  final commands = <String>[];
  int connections = 0;

  SmtpServer get config => configWith();

  SmtpServer configWith({String? username, String? password}) => SmtpServer(
    '127.0.0.1',
    port: _listener.port,
    allowInsecure: true,
    username: username,
    password: password,
  );

  Future<void> start(
    void Function(Socket peer, String line, int connection) respond, {
    bool greeting = true,
  }) async {
    _listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _listener.listen((peer) {
      _peers.add(peer);
      final connection = ++connections;
      if (greeting) peer.write('220 ready\r\n');
      utf8.decoder.bind(peer).transform(const LineSplitter()).listen((line) {
        commands.add(line);
        respond(peer, line, connection);
      }, onError: (Object _) {});
    });
  }

  Future<void> stop() async {
    for (final peer in _peers) {
      peer.destroy();
    }
    await _listener.close();
  }
}

void main() {
  group('authentication', () {
    late _ScriptedServer server;

    /// Offers [mechanism] and answers the credentials with [result].
    Future<void> start(String mechanism, {String result = '235 ok'}) async {
      server = _ScriptedServer();
      // AUTH LOGIN asks for the username and the password, AUTH PLAIN once.
      var prompts = mechanism == 'LOGIN' ? 2 : 1;
      await server.start((peer, line, _) {
        if (line.startsWith('EHLO')) {
          peer.write('250-localhost\r\n250 AUTH $mechanism\r\n');
        } else if (line != 'QUIT') {
          peer.write(prompts-- > 0 ? '334 \r\n' : '$result\r\n');
        }
      });
    }

    tearDown(() => server.stop());

    for (final mechanism in ['LOGIN', 'PLAIN']) {
      test('AUTH $mechanism: rejected credentials', () async {
        await start(mechanism, result: '535 bad credentials');
        await expectLater(
          checkCredentials(server.configWith(username: 'user', password: 'wrong')),
          throwsA(
            isA<SmtpClientAuthenticationException>().having(
              (e) => e.message,
              'message',
              contains('535'),
            ),
          ),
        );
      });

      for (final password in ['secret', 'pässword', 'пароль', '🔑']) {
        test('AUTH $mechanism: "$password" is sent as UTF-8', () async {
          await start(mechanism);
          await checkCredentials(server.configWith(username: 'üser', password: password));
          final sent = server.commands
              .skip(2) // EHLO, AUTH
              .where((line) => line != 'QUIT')
              .map((line) => utf8.decode(base64.decode(line)));
          expect(sent, mechanism == 'LOGIN' ? ['üser', password] : ['\x00üser\x00$password']);
        });
      }
    }
  });

  group('Capabilities', () {
    test('are not read from the domain or from similar keywords', () {
      final capabilities = Capabilities.fromResponse([
        'chunking.starttls.example.com greets you',
        'X-SMTPUTF8-DISABLED',
        'XBINARYMIME',
      ]);
      expect(capabilities.chunking, isFalse);
      expect(capabilities.startTls, isFalse);
      expect(capabilities.smtpUtf8, isFalse);
      expect(capabilities.binaryMime, isFalse);
    });

    test('are case insensitive and all AUTH lines are used', () {
      final capabilities = Capabilities.fromResponse([
        'example.com',
        'StartTls',
        'chunking',
        'BINARYMIME',
        'AUTH PLAIN',
        'AUTH LOGIN  XOAUTH2',
      ]);
      expect(capabilities.startTls, isTrue);
      expect(capabilities.chunking, isTrue);
      expect(capabilities.binaryMime, isTrue);
      expect(capabilities.authPlain, isTrue);
      expect(capabilities.authLogin, isTrue);
      expect(capabilities.authXoauth2, isTrue);
    });
  });

  group('envelope', () {
    const attack = 'sender@example.com> RET=HDRS ENVID=owned';
    final setters = <String, void Function(Message)>{
      'envelopeFrom': (m) => m.envelopeFrom = attack,
      'envelopeTos': (m) => m.envelopeTos = [attack],
      'recipients': (m) => m.recipients.add(attack),
      'ccRecipients': (m) => m.ccRecipients.add(attack),
      'bccRecipients': (m) => m.bccRecipients.add(attack),
      'bccRecipients (CRLF)':
          (m) => m.bccRecipients.add('victim@example.com>\r\nRCPT TO:<attacker@example.net'),
    };
    for (final entry in setters.entries) {
      test('unsafe ${entry.key} is rejected before any command is sent', () async {
        final message = _message();
        entry.value(message);
        final connection = _RecordingConnection();
        await expectLater(
          client.sendSingleMessage(message, connection, null),
          throwsA(isA<SmtpClientCommunicationException>()),
        );
        expect(connection.commands, isEmpty);
      });
    }

    for (final address in [
      '"quoted>name"@example.com',
      r'"quoted\">name"@example.com',
      'user(comment)@example.com',
      'user@example.com.',
    ]) {
      test('$address is sent unchanged', () async {
        final message =
            _message()
              ..envelopeFrom = address
              ..envelopeTos = [address];
        final connection = _RecordingConnection();
        await client.sendSingleMessage(message, connection, null);
        expect(connection.commands.take(2), ['MAIL FROM:<$address>', 'RCPT TO:<$address>']);
      });
    }

    test('empty envelopeFrom is sent as null reverse-path', () async {
      final message = _message()..envelopeFrom = '';
      final connection = _RecordingConnection();
      await client.sendSingleMessage(message, connection, null);
      expect(connection.commands.first, 'MAIL FROM:<>');
    });

    test('empty envelopeTos entry is rejected', () async {
      final message = _message()..envelopeTos = [''];
      final connection = _RecordingConnection();
      await expectLater(
        client.sendSingleMessage(message, connection, null),
        throwsA(isA<SmtpClientCommunicationException>()),
      );
      expect(connection.commands, isEmpty);
    });
  });

  group('Connection', () {
    late _ScriptedServer server;
    late Connection connection;

    Future<void> start(void Function(Socket peer, String line) respond, {Duration? timeout}) async {
      server = _ScriptedServer();
      await server.start((peer, line, _) => respond(peer, line), greeting: false);
      connection = Connection(server.config, timeout: timeout);
      await connection.connect();
    }

    tearDown(() async {
      await server.stop();
      await connection.close();
    });

    test('command with CRLF is rejected before it is written', () async {
      await start((peer, _) => peer.write('250 OK\r\n'));
      await expectLater(
        connection.send('RCPT TO:<victim@example.com>\r\nRCPT TO:<attacker@example.net>'),
        throwsA(isA<SmtpClientCommunicationException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(server.commands, isEmpty);
    });

    test('private command is hidden in errors, server response is not', () async {
      await start((peer, _) => peer.write('535 rejected\r\n'));
      await expectLater(
        connection.send('c2Vuc2l0aXZl', acceptedRespCodes: ['334'], private: true),
        throwsA(
          isA<SmtpClientCommunicationException>().having(
            (e) => e.toString(),
            'message',
            allOf(isNot(contains('c2Vuc2l0aXZl')), contains('535 rejected')),
          ),
        ),
      );
    });

    test('number of continuation lines is limited', () async {
      await start((peer, _) => peer.write('${'250-continue\r\n' * 100}250 done\r\n'));
      await expectLater(
        connection.send('EHLO local'),
        throwsA(isA<SmtpClientCommunicationException>()),
      );
    });

    test('line length is limited', () async {
      await start((peer, _) => peer.write('250 ${'x' * 9000}\r\n'));
      await expectLater(
        connection.send('EHLO local'),
        throwsA(isA<SmtpClientCommunicationException>()),
      );
    });

    test('timeout applies to the whole response', () async {
      await start((peer, _) async {
        try {
          for (var i = 0; i < 10; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
            peer.write('250-continue\r\n');
          }
          peer.write('250 done\r\n');
        } catch (_) {
          // The client closed the connection.
        }
      }, timeout: const Duration(milliseconds: 500));
      await expectLater(connection.send('EHLO local'), throwsA(isA<TimeoutException>()));
    });

    test('response which is not UTF-8 is accepted', () async {
      await start((peer, _) => peer.add(latin1.encode('250 prêt\r\n')));
      final response = await connection.send('NOOP');
      expect(response!.responseCode, '250');
      expect(response.responseLines.single, startsWith('pr'));
    });

    test('bare response code is accepted', () async {
      await start((peer, _) => peer.write('250\r\n'));
      final response = await connection.send('NOOP');
      expect(response!.responseCode, '250');
      expect(response.responseLines, ['']);
    });
  });

  group('closing the connection', () {
    late _ScriptedServer server;

    /// Answers the first line starting with [command] with [answer] and then
    /// resets the connection, without waiting for QUIT.
    Future<void> startResetting(String command, String answer) async {
      server = _ScriptedServer();
      await server.start((peer, line, _) async {
        if (line.startsWith(command)) {
          peer.write(answer);
          await peer.flush();
          peer.setRawOption(_lingerZero);
          peer.destroy();
        } else if (line.startsWith('EHLO')) {
          peer.write('250 localhost\r\n');
        } else if (line == 'DATA') {
          peer.write('354 ready\r\n');
        } else if (line.startsWith('MAIL') || line.startsWith('RCPT')) {
          peer.write('250 OK\r\n');
        }
      });
    }

    tearDown(() => server.stop());

    test('a reset after the message was accepted is not a send failure', () async {
      await startResetting('.', '250 queued\r\n');
      expect(await send(_message(), server.config), isA<SendReport>());

      final connection = PersistentConnection(server.config);
      expect(await connection.send(_message()), isA<SendReport>());
      await connection.close();
    });

    test('a reset does not hide the response of the server', () async {
      await startResetting('MAIL', '552 too big\r\n');
      await expectLater(
        send(_message(), server.config),
        throwsA(
          isA<SmtpClientCommunicationException>().having(
            (e) => e.message,
            'message',
            contains('552 too big'),
          ),
        ),
      );
    });

    test('QUIT is sent after a rejected command', () async {
      server = _ScriptedServer();
      await server.start((peer, line, _) {
        if (line.startsWith('EHLO')) peer.write('250 localhost\r\n');
        if (line.startsWith('MAIL')) peer.write('550 rejected\r\n');
      });
      await expectLater(
        send(_message(), server.config),
        throwsA(isA<SmtpClientCommunicationException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(server.commands.last, 'QUIT');
    });
  });

  group('timeout', () {
    const timeout = Duration(milliseconds: 300);
    late ServerSocket listener;
    final peers = <Socket>[];

    /// Starts a server and returns its configuration.
    Future<SmtpServer> start(void Function(Socket peer) onConnection, {bool ssl = false}) async {
      listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      listener.listen((peer) {
        peers.add(peer);
        onConnection(peer);
      });
      return SmtpServer('127.0.0.1', port: listener.port, allowInsecure: true, ssl: ssl);
    }

    tearDown(() async {
      for (final peer in peers) {
        peer.destroy();
      }
      peers.clear();
      await listener.close();
    });

    test('applies to the TLS handshake (ssl)', () async {
      final config = await start((peer) => peer.listen((_) {}), ssl: true);
      await expectLater(
        send(_message(), config, timeout: timeout),
        throwsA(isA<TimeoutException>()),
      );
    }, timeout: const Timeout(Duration(seconds: 5)));

    test('applies to the TLS handshake (STARTTLS)', () async {
      final config = await start((peer) {
        peer.write('220 ready\r\n');
        peer.listen((data) {
          final line = latin1.decode(data);
          if (line.startsWith('EHLO')) peer.write('250-localhost\r\n250 STARTTLS\r\n');
          if (line.startsWith('STARTTLS')) peer.write('220 go ahead\r\n');
        });
      });
      await expectLater(
        send(_message(), config, timeout: timeout),
        throwsA(isA<TimeoutException>()),
      );
    }, timeout: const Timeout(Duration(seconds: 5)));

    for (final chunking in [false, true]) {
      test('applies if the server stops reading (chunking: $chunking)', () async {
        final config = await start((peer) {
          peer.write('220 ready\r\n');
          late StreamSubscription<List<int>> subscription;
          subscription = peer.listen((data) {
            final line = latin1.decode(data);
            if (line.startsWith('EHLO')) {
              peer.write(chunking ? '250-localhost\r\n250 CHUNKING\r\n' : '250 localhost\r\n');
            } else if (line.startsWith('DATA') || line.startsWith('BDAT')) {
              if (!chunking) peer.write('354 ready\r\n');
              subscription.pause();
            } else {
              peer.write('250 OK\r\n');
            }
          }, onError: (_) {});
        });
        // More than the socket buffers can hold.
        final message =
            _message()..attachments.add(StreamAttachment(Stream.value(Uint8List(20000000)), 'a/b'));
        await expectLater(
          send(message, config, timeout: timeout),
          throwsA(isA<TimeoutException>()),
        );
      }, timeout: const Timeout(Duration(seconds: 10)));
    }
  });

  group('PersistentConnection', () {
    test('validates the message before connecting', () async {
      final server = _ScriptedServer();
      await server.start((_, _, _) {});
      final connection = PersistentConnection(server.config);
      try {
        final message =
            _message()..bccRecipients.add('victim@example.com>\r\nRCPT TO:<attacker@example.net');
        await expectLater(connection.send(message), throwsA(isA<SmtpMessageValidationException>()));
        expect(server.connections, 0);
      } finally {
        await connection.close();
        await server.stop();
      }
    });

    test('reconnects after a failed send', () async {
      final server = _ScriptedServer();
      await server.start((peer, line, connection) {
        if (line.startsWith('EHLO')) {
          peer.write('250 localhost\r\n');
        } else if (line.startsWith('MAIL')) {
          peer.write(connection == 1 ? '550 original failure\r\n' : '250 OK\r\n');
        } else if (line.startsWith('RCPT') || line == '.') {
          peer.write('250 OK\r\n');
        } else if (line == 'DATA') {
          peer.write('354 ready\r\n');
        }
      });
      final connection = PersistentConnection(server.config);
      try {
        await expectLater(
          connection.send(_message()),
          throwsA(
            isA<SmtpClientCommunicationException>().having(
              (e) => e.toString(),
              'message',
              contains('original failure'),
            ),
          ),
        );
        await connection.send(_message());
        expect(server.connections, 2);
      } finally {
        await connection.close();
        await server.stop();
      }
    });

    test('can be closed twice and rejects messages after close', () async {
      final server = _ScriptedServer();
      await server.start((peer, line, _) {
        if (line.startsWith('EHLO')) {
          peer.write('250 localhost\r\n');
        } else if (line == 'DATA') {
          peer.write('354 ready\r\n');
        } else if (line.startsWith('MAIL') || line.startsWith('RCPT') || line == '.') {
          peer.write('250 OK\r\n');
        }
      });
      final connection = PersistentConnection(server.config);
      try {
        // Messages which are queued before close are still sent.
        final queued = connection.send(_message());
        final closed = connection.close();
        await expectLater(connection.send(_message()), throwsStateError);
        expect(await queued, isA<SendReport>());
        await closed;
        await connection.close();
        await expectLater(connection.send(_message()), throwsStateError);
        expect(server.connections, 1);
      } finally {
        await server.stop();
      }
    });
  });
}
