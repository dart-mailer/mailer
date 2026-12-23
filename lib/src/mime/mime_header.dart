part of 'mime.dart';

abstract class Header extends _MimeOutput {
  @override
  Stream<String> out(RenderContext renderContext) => Stream.value(render(renderContext));

  String render(RenderContext renderContext);

  final String _name;

  static const _b64Length = 12; // "=?utf-8?B?".length + "?=".length
  static final _nonAscii = RegExp(r'[^\x20-\x7E]');
  // rfc5322 2.2: printable US-ASCII characters except colon.
  static final _validName = RegExp(r'^[\x21-\x39\x3B-\x7E]+$');

  String _buildValueWithParms(
    String value,
    RenderContext renderContext, [
    Map<String, String>? parms,
  ]) {
    var buffer = StringBuffer();
    if (Header._shouldUseBase64(value, renderContext)) {
      buffer.write('$_name: ');
      buffer.write(_encodeBase64(value));
    } else {
      buffer.write('$_name: $value');
    }
    if (parms != null) {
      for (var entry in parms.entries) {
        if (Header._shouldUseBase64(entry.value, renderContext)) {
          buffer.write('; ${entry.key}="');
          buffer.write(_encodeBase64(entry.value));
          buffer.write('"');
        } else {
          final escaped = entry.value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
          buffer.write('; ${entry.key}="$escaped"');
        }
      }
    }
    buffer.write(eol);
    return buffer.toString();
  }

  /// Outputs the given [addresses].
  String _buildAddressesValue(Iterable<Address> addresses, RenderContext renderContext) {
    var buffer = StringBuffer();
    buffer.write('$_name: ');

    int len = 2; //2 = _$commaSpace
    var second = false;
    for (final address in addresses) {
      final sanitizedName = _safeDisplayName(address), mAddr = _safeHeaderAddress(address);
      var addrLen = mAddr.length;
      if (sanitizedName != null && sanitizedName.isNotEmpty) {
        addrLen += sanitizedName.length + 3;
      } //not accurate but good enough

      if (second) {
        if (len + addrLen > maxEncodedLength) {
          len = 2;
          buffer.write(', $eol ');
        } else {
          buffer.write(', ');
        }
      } else {
        second = true;
      }

      if (sanitizedName == null || sanitizedName.isEmpty) {
        buffer.write(mAddr);
      } else {
        if (_shouldUseBase64(sanitizedName, renderContext)) {
          buffer.write(_encodeBase64(_unquotedDisplayName(address, sanitizedName)));
          buffer.write(' <$mAddr>');
        } else {
          buffer.write('$sanitizedName <$mAddr>');
        }
      }

      len += addrLen;
    }

    buffer.write(eol);
    return buffer.toString();
  }

  // Outputs the given [value] encoded as base64.
  static String _encodeBase64(String value) {
    // Encode with base64.
    var availableLengthForBase64 = maxEncodedLength - _b64Length;

    // Length after base64: ceil(n / 3) * 4
    var lengthBeforeBase64 = (availableLengthForBase64 ~/ 4) * 3;
    var availableLength = lengthBeforeBase64;

    // At least 10 chars (random length).
    if (availableLength < 10) availableLength = 10;

    var buffer = StringBuffer();
    var first = true;
    for (var d in split(convert.utf8.encode(value), availableLength)) {
      if (!first) buffer.write('$eol ');
      buffer.write('=?utf-8?B?${convert.base64.encode(d)}?=');
      first = false;
    }
    return buffer.toString();
  }

  static bool _shouldUseBase64(String value, RenderContext renderContext) {
    // If we have a maxLineLength is it the length of utf8 characters or
    // the length of utf8 bytes?
    // Just to be safe we'll check the bytes.

    // Optimization: if usage of 4 bytes per char is still not exceeding
    // maxLineLength, we don't need to check the byte length.
    if (value.length * 4 > maxLineLength) {
      var byteLength = convert.utf8.encode(value).length;
      if (byteLength > maxLineLength) return true;
    }

    return (!isPrintableRegExp.hasMatch(value) ||
        // Make sure that text which looks like an encoded text is encoded.
        value.contains('=?') ||
        (!renderContext.capabilities.smtpUtf8 && value.contains(_nonAscii)));
  }

  Header(this._name) {
    if (!_validName.hasMatch(_name)) {
      throw InvalidHeaderException('Invalid header name');
    }
  }
}

class TextHeader extends Header {
  final String value;
  final Map<String, String>? parameters;

  TextHeader(super.name, String value, [Map<String, String>? parameters = const {}])
    : value = _safeHeaderText(name, value),
      parameters = parameters?.map((key, value) => MapEntry(key, _safeHeaderText(name, value)));

  @override
  String render(RenderContext renderContext) =>
      _buildValueWithParms(value, renderContext, parameters);
}

class AddressHeader extends Header {
  final Address _address;

  AddressHeader(super.name, this._address) {
    _safeHeaderAddress(_address);
  }

  @override
  String render(RenderContext renderContext) => _buildAddressesValue([_address], renderContext);
}

class AddressListHeader extends Header {
  final Iterable<Address> _addresses;

  AddressListHeader(super.name, this._addresses) {
    for (final address in _addresses) {
      _safeHeaderAddress(address);
    }
  }

  @override
  String render(RenderContext renderContext) => _buildAddressesValue(_addresses, renderContext);
}

final _unsafeUnquotedHeaderAddr = RegExp(r'[<>"]');

// Quoting in an addr-spec is only valid for a complete local-part at the start
// (after optional leading whitespace). Reject `<`, `>` or `"` anywhere else,
// unclosed quotes, and trailing backslashes before the closing `>`.
bool _isSafeAngleAddrSpec(String value) {
  if (value.endsWith(r'\')) return false;
  final trimmed = value.trimLeft();
  if (!trimmed.startsWith('"')) {
    return !_unsafeUnquotedHeaderAddr.hasMatch(trimmed);
  }
  for (var i = 1; i < trimmed.length; i++) {
    if (trimmed[i] == r'\') {
      i++;
      if (i >= trimmed.length) return false;
    } else if (trimmed[i] == '"') {
      final suffix = trimmed.substring(i + 1).trimLeft();
      return (suffix.isEmpty || suffix.startsWith('@')) &&
          !_unsafeUnquotedHeaderAddr.hasMatch(suffix);
    }
  }
  return false;
}

// Header folding is legal only at CRLF followed by whitespace. Unfold it
// before output, retaining legal HT in CFWS and rejecting all other controls.
String _safeHeaderText(String headerName, String value) {
  try {
    return unfoldHeaderValue(value);
  } on FormatException catch (e) {
    throw InvalidHeaderException('Invalid value for header $headerName: ${e.message}');
  }
}

String? _safeDisplayName(Address address) {
  try {
    final name = address.sanitizedName;
    // [Address.sanitizedName] can be overridden.
    return name == null ? null : unfoldHeaderValue(name);
  } on FormatException catch (e) {
    throw InvalidHeaderException('Invalid display name in header: ${e.message}');
  }
}

/// Encoded words must not contain the quotes added by [sanitizeName].
String _unquotedDisplayName(Address address, String sanitizedName) {
  final name = address.name;
  try {
    if (name != null && sanitizeName(name) == sanitizedName) return unfoldHeaderValue(name);
  } on FormatException {
    // An overridden [Address.sanitizedName] has replaced the invalid name.
  }
  return sanitizedName;
}

String _safeHeaderAddress(Address address) {
  final String value;
  try {
    value = unfoldHeaderValue(address.encodedAddress);
  } on FormatException {
    throw InvalidHeaderException('Invalid address in header');
  }
  if ((_safeDisplayName(address) ?? '').isNotEmpty && !_isSafeAngleAddrSpec(value)) {
    throw InvalidHeaderException('Invalid address in header');
  }
  return value;
}

class ContentTypeHeader extends Header {
  final String _boundary;
  final MultipartType _multipartType;

  ContentTypeHeader(String boundary, MultipartType multipartType, {String name = 'content-type'})
    : _boundary = boundary,
      _multipartType = multipartType,
      super(name);

  @override
  String render(RenderContext renderContext) =>
      '$_name: multipart/${_multipartType.name};boundary="$_boundary"$eol';
}

class DateHeader extends Header {
  final DateTime _dateTime;

  static final DateFormat _dateFormat = DateFormat('EEE, dd MMM yyyy HH:mm:ss +0000', 'en_US');

  DateHeader(super.name, this._dateTime);

  @override
  String render(RenderContext renderContext) =>
      '$_name: ${_dateFormat.format(_dateTime.toUtc())}$eol';
}

final _messageIdRandom = Random.secure();
final _domainSuffix = RegExp(r'@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*)$');

/// Builds a unique message identifier (rfc5322 3.6.4).
///
/// The right side is the domain of the sender. The name of this computer would
/// also be possible, but doesn't concern the recipients.
String _buildMessageId(Address from) {
  final domain = _domainSuffix.firstMatch(from.encodedAddress)?.group(1) ?? 'localhost';
  final id =
      List.generate(
        16,
        (_) => _messageIdRandom.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
  return '<$id@$domain>';
}

Iterable<Header> _buildHeaders(Message message) {
  const noCustom = ['content-type', 'mime-version'];

  final headers = <Header>[];
  var msgHeader = message.headers;

  var msgHeaderNames = <String>{};

  // Add all custom headers which are not in [noCustom].
  msgHeader.forEach((name, value) {
    name = name.toLowerCase();
    msgHeaderNames.add(name);
    if (noCustom.contains(name)) return;

    if (value is String && value.contains('@')) {
      headers.add(AddressHeader(name, Address(value)));
    } else if (value is String) {
      headers.add(TextHeader(name, value));
    } else if (value is DateTime) {
      headers.add(DateHeader(name, value));
    } else if (value is Address) {
      headers.add(AddressHeader(name, value));
    } else if (value is Iterable<Address>) {
      headers.add(AddressListHeader(name, value));
    } else if (value is Iterable<String> && value.every((s) => (s).contains('@'))) {
      headers.add(AddressListHeader(name, value.map((a) => Address(a))));
    } else {
      throw InvalidHeaderException('Type of value for $name is invalid');
    }
  });

  if (!msgHeaderNames.contains('subject') && message.subject != null) {
    headers.add(TextHeader('subject', message.subject!));
  }

  if (!msgHeaderNames.contains('from')) {
    headers.add(AddressHeader('from', message.fromAsAddress));
  }

  if (!msgHeaderNames.contains('to')) {
    var tos = message.recipientsAsAddresses;
    if (tos.isNotEmpty) headers.add(AddressListHeader('to', tos));
  }

  if (!msgHeaderNames.contains('cc')) {
    var ccs = message.ccsAsAddresses;
    if (ccs.isNotEmpty) headers.add(AddressListHeader('cc', ccs));
  }

  if (!msgHeaderNames.contains('date')) {
    headers.add(
      DateHeader(
        'date',
        message.headers['date'] is DateTime ? message.headers['date'] as DateTime : DateTime.now(),
      ),
    );
  }

  if (!msgHeaderNames.contains('message-id')) {
    headers.add(TextHeader('message-id', _buildMessageId(message.fromAsAddress)));
  }

  if (!msgHeaderNames.contains('x-mailer')) {
    headers.add(TextHeader('x-mailer', 'Dart Mailer library'));
  }

  headers.add(TextHeader('mime-version', '1.0'));

  return headers;
}

class DynamicHeader extends Header {
  final String Function(RenderContext) _resolver;
  DynamicHeader(super.name, this._resolver);

  @override
  String render(RenderContext info) => '$_name: ${_resolver(info)}$eol';
}
