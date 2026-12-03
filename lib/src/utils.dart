// Printable characters: exclude control (Cc), format (Cf), line/paragraph
// separators (Zl, Zp), and unpaired UTF-16 surrogates (Cs).
final isPrintableRegExp = RegExp(r'^[^\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Cs}]*$', unicode: true);
