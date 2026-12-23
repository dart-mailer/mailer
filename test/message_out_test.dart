library;

import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:mailer/mailer.dart';
import 'package:mailer/src/smtp/capabilities.dart';
import 'package:mailer/src/mime/mime.dart';
import 'package:test/test.dart';

part 'messages/message_helpers.dart';

part 'messages/message_simple_utf8.dart';

part 'messages/message_utf8_from_header.dart';

part 'messages/message_utf8_long_subject_long_body.dart';

part 'messages/message_text_html_only.dart';

part 'messages/message_all.dart';

class MessageTest {
  final String name;
  final Message message;
  final String messageRegExpWithUtf8;
  final String messageRegExpWithoutUtf8;
  final Map<String, String> stringReplacements;

  MessageTest(
    this.name,
    this.message,
    this.messageRegExpWithUtf8,
    this.messageRegExpWithoutUtf8, {
    this.stringReplacements = const {},
  });
}

final testCases = [
  messageSimpleUtf8,
  messageUtf8FromHeader,
  messageUtf8LongSubjectLongBodyBelowLineLength,
  messageUtf8LongSubjectLongBodyAboveLineLength,
  messageHtmlOnly,
  messageTextOnly,
  messageAll,
];

Future<bool> testMessage(
  Message message,
  String expectedRegExp, {
  bool smtpUtf8 = true,
  Map<String, String> stringReplacements = const {},
}) async {
  var irContent = MimeMessage(message);
  var capabilities = capabilitiesForTesting(smtpUtf8: smtpUtf8);
  var data = irContent.data(capabilities);
  var m = await data.fold<List<int>>(<int>[], (previous, element) {
    previous.addAll(element);
    return previous;
  });
  var mUtf8 = utf8.decoder.convert(m);
  stringReplacements.forEach((replaceThis, withThis) {
    mUtf8 = mUtf8.replaceAll(replaceThis, withThis);
  });
  return RegExp(expectedRegExp, multiLine: true).hasMatch(mUtf8);
}

void main() {
  Logger.root.level = Level.ALL;
  // Logger.root.onRecord.listen((LogRecord rec) =>
  //     print('${rec.level.name}: ${rec.time}: ${rec.message}'));

  group('message-id', () {
    Message message(String from) =>
        Message()
          ..from = from
          ..recipients.add('recipient@example.com')
          ..text = 'hello';

    Future<String> messageId(Message message) async {
      final rendered =
          await MimeMessage(message).data(capabilitiesForTesting()).transform(utf8.decoder).join();
      return RegExp('message-id: (.*)\r\n').allMatches(rendered).single.group(1)!;
    }

    test('is unique and uses the domain of the sender', () async {
      final m = message('sender@müller.example');
      final ids = {await messageId(m), await messageId(m)};
      expect(ids, hasLength(2));
      expect(ids, everyElement(matches(r'^<[0-9a-f]{32}@xn--mller-kva\.example>$')));
    });

    for (final from in ['Group:;', 'bob@[127.0.0.1]', 'bob@example.com (Support)', 'bob']) {
      test('is valid if the sender is $from', () async {
        expect(await messageId(message(from)), matches(r'^<[0-9a-f]{32}@localhost>$'));
      });
    }

    test('can be replaced', () async {
      final m = message('sender@example.com')..headers['Message-ID'] = '<my-id@example.com>';
      expect(await messageId(m), '<my-id@example.com>');
    });
  });

  for (var testCase in testCases) {
    // If we have a StreamAttachment we can't send the same message twice.
    // In this case the testCase is a function which generates a `MessageTest`
    var tcUtf8 = (testCase is Function ? testCase() : testCase) as MessageTest;
    test(
      'message is correctly converted ${tcUtf8.name} (utf8)',
      () async => expect(
        testMessage(
          tcUtf8.message,
          tcUtf8.messageRegExpWithUtf8,
          smtpUtf8: true,
          stringReplacements: tcUtf8.stringReplacements,
        ),
        completion(equals(true)),
        reason: '${tcUtf8.name} (smtpUtf8)',
      ),
    );

    // Recreate the testCase (for StreamAttachments)
    final tcWithoutUtf8 = (testCase is Function ? testCase() : testCase) as MessageTest;
    test(
      'message is correctly converted ${tcWithoutUtf8.name} (without utf8)',
      () async => expect(
        testMessage(
          tcWithoutUtf8.message,
          tcWithoutUtf8.messageRegExpWithoutUtf8,
          smtpUtf8: false,
          stringReplacements: tcUtf8.stringReplacements,
        ),
        completion(equals(true)),
        reason: '${tcWithoutUtf8.name} (smtpUtf8 false)',
      ),
    );
  }

  test('boundaries are valid, unique and not based on the time', () async {
    final boundaries = <String>{};
    for (var i = 0; i < 100; i++) {
      final message =
          Message()
            ..from = 'sender@example.com'
            ..recipients.add('recipient@example.com')
            ..text = 'text'
            ..html = 'html';
      final rendered =
          await MimeMessage(message).data(capabilitiesForTesting()).transform(utf8.decoder).join();
      boundaries.add(RegExp('boundary="(.*)"').firstMatch(rendered)!.group(1)!);
    }
    expect(boundaries, hasLength(100));
    // rfc2046 5.1.1: at most 70 characters.
    expect(boundaries, everyElement(matches(RegExp(r'^mailer-\?=_[A-Za-z0-9_-]{24}$'))));
  });

  group('header injection', () {
    Message message() =>
        Message()
          ..from = 'sender@example.com'
          ..recipients.add('recipient@example.com')
          ..text = 'hello';

    Future<String> render(Message message, {bool smtpUtf8 = false}) async => utf8.decode(
      await MimeMessage(
        message,
      ).data(capabilitiesForTesting(smtpUtf8: smtpUtf8)).expand((part) => part).toList(),
    );

    test('address header with CRLF is rejected', () {
      final m = message()..headers['reply-to'] = const Address('a@example.com\r\nx-injected: yes');
      expect(() => MimeMessage(m), throwsA(isA<InvalidHeaderException>()));
    });

    test('folding whitespace in address headers is unfolded', () async {
      final m = message()..headers['reply-to'] = const Address('bob@example.com\r\n (Support)');
      expect(await render(m), contains('reply-to: bob@example.com (Support)\r\n'));
    });

    test('attachment filename remains inside its quoted parameter', () async {
      final m =
          message()..attachments.add(StringAttachment('x', fileName: r'a\"; x-injected="yes'));
      expect(await render(m), contains(r'filename="a\\\"; x-injected=\"yes"'));
    });

    test('ASCII display names with specials are quoted when rendered', () async {
      final spoofed =
          message()..from = const Address('real@example.com', 'Acme <billing@acme.com>');
      expect(
        await render(spoofed),
        contains('from: "Acme <billing@acme.com>" <real@example.com>\r\n'),
      );

      final titled = message()..from = const Address('smith@example.com', 'Dr. Smith');
      expect(await render(titled), contains('from: "Dr. Smith" <smith@example.com>\r\n'));
    });

    test('non-ASCII display name with specials encodes without quotes in base64', () async {
      const displayName = 'Dr. Müller (Société "X")';
      final m = message()..from = const Address('sender@example.com', displayName);

      final renderedAscii = await render(m, smtpUtf8: false);
      final expectedBase64 = base64.encode(utf8.encode(displayName));
      expect(renderedAscii, contains('from: =?utf-8?B?$expectedBase64?= <sender@example.com>\r\n'));

      final renderedUtf8 = await render(m, smtpUtf8: true);
      expect(
        renderedUtf8,
        contains(
          r'from: "Dr. Müller (Société \"X\")" <sender@example.com>'
          '\r\n',
        ),
      );
    });

    test('empty display name is omitted when rendering', () async {
      final m = message()..from = const Address('bob@example.com', '');
      expect(await render(m), contains('from: bob@example.com\r\n'));
    });

    for (final bad in [
      'evil@example.com>, <victim@example.com',
      'evil@example.com"> , <"victim@example.com',
      '<bob@example.com>',
      '"unclosed@example.com',
      r'bob@example.com\',
    ]) {
      test('rejects angle-bracket breakout with display name: ${jsonEncode(bad)}', () {
        final m = message()..headers['reply-to'] = Address(bad, 'Bob');
        expect(() => MimeMessage(m), throwsA(isA<InvalidHeaderException>()));
      });
    }

    test(
      'allows valid quoted local-part and CFWS with display name, and nameless angle-addr',
      () async {
        final m =
            message()
              ..headers['reply-to'] = const Address('"quoted>name"@example.com', 'Bob')
              ..headers['sender'] = const Address('bob@example.com (Support)', 'Bob')
              ..headers['message-id'] = '<id@example.com>';
        final rendered = await render(m);
        expect(rendered, contains('reply-to: Bob <"quoted>name"@example.com>\r\n'));
        expect(rendered, contains('sender: Bob <bob@example.com (Support)>\r\n'));
        expect(rendered, contains('message-id: <id@example.com>\r\n'));
      },
    );

    const invalid = ['a\nb', 'a\rb', 'a\r\nx-injected: yes', 'a\r\n', 'a\x00b', 'a\n\uDC00b'];
    final setters = <String, void Function(Message, String)>{
      'subject': (m, value) => m.subject = value,
      'display name': (m, value) => m.from = Address('sender@example.com', value),
      'recipient display name':
          (m, value) => m.recipients.add(Address('recipient@example.com', value)),
      'overridden sanitizedName': (m, value) => m.from = _CustomNameAddress(value),
      'custom header': (m, value) => m.headers['x-custom'] = value,
      'attachment file name':
          (m, value) => m.attachments.add(StringAttachment('x', fileName: value)),
      'attachment content type':
          (m, value) => m.attachments.add(StringAttachment('x', contentType: value)),
      'attachment content id': (m, value) => m.attachments.add(StringAttachment('x')..cid = value),
      'attachment header':
          (m, value) =>
              m.attachments.add(StringAttachment('x')..additionalHeaders['x-custom'] = value),
    };
    setters.forEach((name, set) {
      test('line breaks and control characters are rejected: $name', () {
        for (final value in invalid) {
          final m = message();
          set(m, value);
          expect(
            () => MimeMessage(m),
            throwsA(isA<InvalidHeaderException>()),
            reason: jsonEncode(value),
          );
        }
      });
    });

    test('folded values are unfolded', () async {
      final m =
          message()
            ..subject = 'a\r\n b'
            ..from = const Address('sender@example.com', 'Smith,\r\n Bob')
            ..attachments.add(StringAttachment('x', fileName: 'a\r\n b.txt'));
      final rendered = await render(m);
      expect(rendered, contains('subject: a b\r\n'));
      expect(rendered, contains('from: "Smith, Bob" <sender@example.com>\r\n'));
      expect(rendered, contains('filename="a b.txt"'));

      final encoded = message()..from = const Address('sender@example.com', 'Müller,\r\n Bob');
      expect(await render(encoded), contains(base64.encode(utf8.encode('Müller, Bob'))));
    });

    test('an overridden sanitizedName can replace an invalid name', () async {
      final m = message()..from = const _CustomNameAddress('Jörg', name: 'Jörg\n');
      expect(await render(m), contains(base64.encode(utf8.encode('Jörg'))));
    });
  });
}

class _CustomNameAddress extends Address {
  @override
  final String sanitizedName;

  const _CustomNameAddress(this.sanitizedName, {String? name}) : super('sender@example.com', name);
}
