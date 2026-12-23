import 'package:meta/meta.dart';
import 'package:punycoder/punycoder.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

import '../utils.dart';

// rfc5322 3.2.3: specials that must not appear unquoted in a display name.
final _quotableNameRegExp = RegExp(r'[",.<>()\[\]:;@\\]');

@internal
String? sanitizeName(String? name) {
  if (name == null) return null;
  name = unfoldHeaderValue(name);

  // Quote the name if it contains an RFC 5322 special.
  if (name.contains(_quotableNameRegExp)) {
    return '"${name.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
  }

  return name;
}

class Address {
  final String? name;
  final String mailAddress;

  const Address(this.mailAddress, [this.name]);

  /// The name used to output to SMTP server.
  /// Implementation can override it to pre-process the name before sending.
  /// For example, providing a default name for certain address, or quoting it.
  ///
  /// Throws a [FormatException] if [name] contains line breaks or other control
  /// characters except tab. Messages with such a name are rejected.
  String? get sanitizedName => sanitizeName(name);

  /// Returns the mail address with the domain encoded using IDNA (Punycode).
  ///
  /// This properly handles internationalized domain names by:
  /// 1. Normalizing Unicode to NFC
  /// 2. Converting the domain to Punycode using [emailToAscii]
  ///
  /// The local-part (before @) is not modified by [emailToAscii].
  String get encodedAddress {
    try {
      if (!mailAddress.contains('@')) {
        return mailAddress;
      }

      // Normalize to NFC before encoding
      final normalized = unorm.nfc(mailAddress);

      return emailToAscii(normalized);
    } catch (_) {
      return mailAddress;
    }
  }

  @override
  String toString() => "${name ?? ''} <$mailAddress>";
}

final _commaCodeUnit = ','.codeUnitAt(0);
final _quoteCodeUnit = '"'.codeUnitAt(0);
final _atCodeUnit = '@'.codeUnitAt(0);
final _openAngleBracket = '<'.codeUnitAt(0);
final _closeAngleBracket = '>'.codeUnitAt(0);
final _backslashCodeUnit = r'\'.codeUnitAt(0);

/// Parse a comma-separated list of rfc5322 3.4 mailboxes to a `List<Address>`.
/// Does not handle rfc5322 comments.
List<Address> parseMailboxes(String addresses) {
  var result = <Address>[];
  var inAngleBrackets = false;
  var hadAngleBrackets = false;
  var nameOrEmail = <int>[];
  var email = <int>[];
  var name = <int>[];
  // Quoted and unquoted text in front of the angle brackets.
  var phrase = <int>[];

  void addAddress() {
    String text(List<int> codeUnits) => String.fromCharCodes(codeUnits).trim();

    if (email.isEmpty) {
      email = nameOrEmail;
    } else if (name.isEmpty) {
      name = nameOrEmail;
    } else if (text(phrase).isNotEmpty) {
      name = phrase;
    }

    if (text(email).isNotEmpty) result.add(Address(text(email), text(name)));

    email = [];
    name = [];
    nameOrEmail = [];
    phrase = [];
    inAngleBrackets = false;
    hadAngleBrackets = false;
  }

  var codeUnits = addresses.codeUnits;
  for (var p = 0; p < codeUnits.length; p++) {
    var c = codeUnits[p];
    if (c == _quoteCodeUnit) {
      final start = p;
      final content = <int>[];
      for (p++; p < codeUnits.length && codeUnits[p] != _quoteCodeUnit; p++) {
        // Handle \ escape - \" inside of quotes
        if (codeUnits[p] == _backslashCodeUnit && ++p >= codeUnits.length) break;
        content.add(codeUnits[p]);
      }
      // p is now the position of the closing quote.
      final isLocalPart = p + 1 < codeUnits.length && codeUnits[p + 1] == _atCodeUnit;
      if (inAngleBrackets || isLocalPart) {
        // The quotes are part of the address: "john doe"@example.com
        final quoted = codeUnits.sublist(start, p < codeUnits.length ? p + 1 : p);
        (inAngleBrackets ? email : nameOrEmail).addAll(quoted);
      } else {
        name.addAll(content);
        if (!hadAngleBrackets) phrase.addAll(content);
      }
    } else if (inAngleBrackets) {
      if (c == _closeAngleBracket) {
        inAngleBrackets = false;
      } else {
        email.add(c);
      }
    } else if (c == _commaCodeUnit) {
      addAddress();
    } else if (c == _openAngleBracket) {
      inAngleBrackets = true;
      hadAngleBrackets = true;
    } else {
      nameOrEmail.add(c);
      if (!hadAngleBrackets) phrase.add(c);
    }
  }

  // Catch last one, if any.
  addAddress();

  return result;
}
