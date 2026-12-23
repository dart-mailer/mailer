import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:mailer/mailer.dart';
import 'package:mailer/smtp_server.dart';
import 'package:mailer/src/mime/encoder.dart';
import 'package:mailer/src/smtp/buffering_stream_transformer.dart';
import 'package:test/test.dart';

import 'mock_smtp_server.dart';

/// The expected encoding (rfc2045 6.8), without an eol after the last line.
String _referenceEncoding(List<int> data) =>
    RegExp('.{1,76}').allMatches(base64.encode(data)).map((match) => match.group(0)).join('\r\n');

Stream<List<int>> _chunks(List<int> data, int size) async* {
  for (var i = 0; i < data.length; i += size) {
    yield data.sublist(i, min(i + size, data.length));
  }
}

void main() {
  group('Base64ContentEncoder', () {
    Future<String> encode(Stream<List<int>> input) =>
        Base64ContentEncoder().encode(input).transform(ascii.decoder).join();

    final random = Random(1);
    const block = 57 * 1024;
    for (final length in [0, 1, 2, 3, 56, 57, 58, 114, 1000, block - 1, block, block + 1, 200000]) {
      test('encodes $length bytes independently of the chunk size', () async {
        final data = Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
        final expected = _referenceEncoding(data);
        for (final chunkSize in [if (length <= 1000) 1, 56, 57, 58, 4096, 65536, 1000000]) {
          expect(await encode(_chunks(data, chunkSize)), expected, reason: 'chunks of $chunkSize');
        }
      });
    }

    test('forwards errors', () {
      final input = Stream<List<int>>.error(const FileSystemException('missing'));
      expect(encode(input), throwsA(isA<FileSystemException>()));
    });
  });

  test('BufferingStreamTransformer combines small chunks', () async {
    final input = Stream.fromIterable([
      [1, 2],
      [3, 4],
      [5],
      [6, 7, 8, 9],
      [10],
    ]);
    expect(await input.transform(BufferingStreamTransformer(3)).toList(), [
      [1, 2, 3, 4],
      [5],
      [6, 7, 8, 9],
      [10],
    ]);
  });

  for (final chunking in [false, true]) {
    group('attachments (chunking: $chunking)', () {
      late MockSmtpServer server;

      Future<SendReport> sendWith(Attachment attachment) => send(
        Message()
          ..from = 'sender@example.com'
          ..recipients.add('recipient@example.com')
          ..text = 'hello'
          ..attachments.add(attachment),
        SmtpServer('localhost', port: server.port, allowInsecure: true),
      );

      setUp(() async {
        server = MockSmtpServer()..advertiseChunking = chunking;
        await server.start();
      });

      tearDown(() => server.stop());

      test('a missing file is an error and the message is not sent', () async {
        await expectLater(
          sendWith(FileAttachment(File('test/does_not_exist.pdf'))),
          throwsA(isA<FileSystemException>()),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(server.serverLog, isNot(contains('.')));
        expect(server.serverLog, isNot(contains('BDAT 0 LAST')));
      });

      test('an error after some data is an error and the message is not sent', () async {
        Stream<List<int>> failing() async* {
          yield Uint8List(200000);
          throw const FormatException('broken source');
        }

        await expectLater(
          sendWith(StreamAttachment(failing(), 'application/octet-stream')),
          throwsA(isA<FormatException>()),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(server.serverLog, isNot(contains('.')));
        expect(server.serverLog, isNot(contains('BDAT 0 LAST')));
      });
    });
  }

  test('a paused consumer pauses the source of an attachment', () async {
    var produced = 0;
    Stream<List<int>> source() async* {
      for (var i = 0; i < 1000; i++) {
        produced++;
        yield Uint8List(65536);
      }
    }

    final output = Base64ContentEncoder()
        .encode(source())
        .transform(BufferingStreamTransformer(65536));
    final subscription = output.listen(null);
    subscription.onData((_) => subscription.pause());
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(produced, lessThan(10));
    await subscription.cancel();
  });
}
