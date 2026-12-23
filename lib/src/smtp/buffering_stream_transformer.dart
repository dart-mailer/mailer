import 'dart:async';
import 'dart:typed_data';

/// Combines small chunks to chunks of at least [bufferSize] bytes.
///
/// Errors are forwarded, and the input is paused together with the output.
class BufferingStreamTransformer extends StreamTransformerBase<List<int>, List<int>> {
  final int bufferSize;

  BufferingStreamTransformer(this.bufferSize);

  @override
  Stream<List<int>> bind(Stream<List<int>> stream) async* {
    final buffer = BytesBuilder();

    await for (final data in stream) {
      if (data.length >= bufferSize) {
        if (buffer.isNotEmpty) yield buffer.takeBytes();
        yield data;
      } else {
        buffer.add(data);
        if (buffer.length >= bufferSize) yield buffer.takeBytes();
      }
    }

    if (buffer.isNotEmpty) yield buffer.takeBytes();
  }
}
