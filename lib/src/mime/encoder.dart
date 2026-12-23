import 'dart:async';
import 'dart:convert' as convert;
import 'dart:typed_data';

import 'mime.dart';
import 'stream_splitter.dart';

abstract class ContentEncoder {
  String get transferEncoding;
  Stream<List<int>> encode(Stream<List<int>> input);
}

class Base64ContentEncoder extends ContentEncoder {
  // 3 bytes are encoded to 4 characters.
  static const _bytesPerLine = maxBase64LineLength ~/ 4 * 3;
  static const _blockSize = 1024 * _bytesPerLine;

  @override
  String get transferEncoding => 'base64';

  /// Encodes [input] as lines of [maxBase64LineLength] characters. The last line
  /// doesn't end with an end of line.
  ///
  /// Errors of [input] are forwarded, and [input] is paused together with the
  /// returned stream.
  @override
  Stream<List<int>> encode(Stream<List<int>> input) async* {
    final pending = BytesBuilder();
    var first = true;

    await for (final data in input) {
      pending.add(data);
      if (pending.length < _blockSize) continue;

      final bytes = pending.takeBytes();
      var start = 0;
      for (; bytes.length - start >= _blockSize; start += _blockSize) {
        yield _encodeLines(Uint8List.sublistView(bytes, start, start + _blockSize), first);
        first = false;
      }
      pending.add(Uint8List.sublistView(bytes, start));
    }

    if (pending.isNotEmpty) yield _encodeLines(pending.takeBytes(), first);
  }

  /// Every line but the [first] one of the content is preceded by an eol.
  static Uint8List _encodeLines(Uint8List bytes, bool first) {
    final encoded = convert.base64.encode(bytes);
    final lines = BytesBuilder(copy: false);
    for (var start = 0; start < encoded.length; start += maxBase64LineLength) {
      if (!first || start > 0) lines.add(_eol);
      final end = start + maxBase64LineLength;
      lines.add(
        convert.ascii.encode(encoded.substring(start, end < encoded.length ? end : encoded.length)),
      );
    }
    return lines.takeBytes();
  }

  static final _eol = convert.ascii.encode(eol);
}

class BinaryContentEncoder extends ContentEncoder {
  @override
  String get transferEncoding => 'binary';

  @override
  Stream<List<int>> encode(Stream<List<int>> input) => input;
}
