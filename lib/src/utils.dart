// Printable characters: exclude control (Cc), format (Cf), line/paragraph
// separators (Zl, Zp), and unpaired UTF-16 surrogates (Cs).
final isPrintableRegExp = RegExp(r'^[^\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Cs}]*$', unicode: true);

final _foldingLineBreak = RegExp(r'\r\n(?=[ \t])');
final _controlCharacter = RegExp(r'[\x00-\x08\x0A-\x1F\x7F]');

/// Removes the line breaks of folded header values (rfc5322 2.2.3).
///
/// Throws a [FormatException] if [value] contains other line breaks or control
/// characters except tab.
String unfoldHeaderValue(String value) {
  final unfolded = value.replaceAll(_foldingLineBreak, '');
  if (_controlCharacter.hasMatch(unfolded)) {
    throw const FormatException('Line breaks and control characters are not allowed');
  }
  return unfolded;
}
