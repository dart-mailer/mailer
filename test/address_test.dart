import 'package:test/test.dart';
import 'package:mailer/src/core/address.dart';

void main() {
  final parseMailboxesCases = [
    {
      'test': '',
      'values': <Address>[],
    },
    {
      'test': '  bob@example.com  ',
      'values': [Address('bob@example.com', '')],
    },
    {
      'test': '  <bob@example.com>  ',
      'values': [Address('bob@example.com', '')],
    },
    {
      'test': '  Bob Example    <bob@example.com>   ',
      'values': [Address('bob@example.com', 'Bob Example')],
    },
    {
      'test': ' "  Bob Example  "  <bob@example.com> ',
      'values': [Address('bob@example.com', 'Bob Example')],
    },
    {
      'test': '"Example, Bob J." <bob@example.com>',
      'values': [Address('bob@example.com', 'Example, Bob J.')],
    },
    {
      'test': r'"Example, Robert \"Bob\" \J." <bob@example.com>',
      'values': [Address('bob@example.com', r'Example, Robert "Bob" J.')],
    },
    {
      'test': r'"john, \"doe\""@example.com, jim@example.com',
      'values': [Address(r'"john, \"doe\""@example.com', ''), Address('jim@example.com', '')],
    },
    {
      'test': r'John <"john, \"> doe"@example.com>',
      'values': [Address(r'"john, \"> doe"@example.com', 'John')],
    },
    {
      'test': '"Example, Bob" J. <bob@example.com>, Bob "The Builder" <bob2@example.com>',
      'values': [
        Address('bob@example.com', 'Example, Bob J.'),
        Address('bob2@example.com', 'Bob The Builder'),
      ],
    },
    {
      'test': 'bob@example.com, , ',
      'values': [Address('bob@example.com', '')],
    },
    {
      'test': ' <bob@example.com> Bob, "Jim" jim@example.com',
      'values': [Address('bob@example.com', 'Bob'), Address('jim@example.com', 'Jim')],
    },
    {
      'test': r'bob@example.com, "unclosed <jim@example.com>\',
      'values': [Address('bob@example.com', '')],
    },
    {
      'test': 'bob@example.com,jim@example.com',
      'values': [Address('bob@example.com', ''), Address('jim@example.com', '')],
    },
    {
      'test': r'''
        <bob@example.com>, 
        bob2@example.com, 
        Bob Example <bob3@example.com>, 
        "Bob Example" <bob4@example.com>',
        "Example, Robert \"Bob\" \J." <bob5@example.com>
        ''',
      'values': [
        Address('bob@example.com', ''),
        Address('bob2@example.com', ''),
        Address('bob3@example.com', 'Bob Example'),
        Address('bob4@example.com', 'Bob Example'),
        Address('bob5@example.com', r'Example, Robert "Bob" J.'),
      ],
    },
  ];

  for (var t in parseMailboxesCases) {
    test('parseMailboxes: ${(t['test'] as String).replaceAll(RegExp(r'\s+'), ' ')}', () {
      final addresses = parseMailboxes(t['test'] as String);
      final expected = t['values'] as List<Address>;
      expect(addresses.length, expected.length);
      for (var i = 0; i < expected.length; i++) {
        expect(addresses[i].name, expected[i].name, reason: '[$i].name');
        expect(addresses[i].mailAddress, expected[i].mailAddress, reason: '[$i].mailAddress');
      }
    });
  }

  test('Sanitized name', () {
    expect('Regular Name', Address('x@x.com', 'Regular Name').sanitizedName);
    expect(null, Address('x@x.com').sanitizedName);
    expect('"Smith, Bob"', Address('x@x.com', 'Smith, Bob').sanitizedName);
    expect(r'"Robert \"Bob\" Smith"', Address('x@x.com', r'Robert "Bob" Smith').sanitizedName);
    expect(r'"Smith, Bob\\"', Address('x@x.com', r'Smith, Bob\').sanitizedName);
    // Other RFC 5322 specials must be quoted too, otherwise the display name
    // can be parsed as a separate address.
    expect(
      '"Acme <billing@acme.com>"',
      Address('x@x.com', 'Acme <billing@acme.com>').sanitizedName,
    );
    expect('"Team: Ops;"', Address('x@x.com', 'Team: Ops;').sanitizedName);
    expect('"Bob (work)"', Address('x@x.com', 'Bob (work)').sanitizedName);
    expect(r'"a\\b"', Address('x@x.com', r'a\b').sanitizedName);
    expect('"Dr. Smith"', Address('x@x.com', 'Dr. Smith').sanitizedName);
    expect('".Smith"', Address('x@x.com', '.Smith').sanitizedName);
    expect('"Bob [EU]"', Address('x@x.com', 'Bob [EU]').sanitizedName);
  });

  test('Sanitized name rejects line breaks', () {
    expect(() => Address('x@x.com', 'Smith, \r\nBob').sanitizedName, throwsFormatException);
    expect(Address('x@x.com', 'Smith,\r\n Bob').sanitizedName, '"Smith, Bob"');
  });
}
