/// Incremental JPEG frame extractor for multipart MJPEG HTTP streams.
///
/// Extracts complete JPEG frames delimited by SOI (`0xFF 0xD8`) and
/// EOI (`0xFF 0xD9`) markers across arbitrary TCP chunk boundaries.
library;

import 'dart:typed_data';

class MjpegFrameParser {
  MjpegFrameParser({this.maxBufferBytes = 2 * 1024 * 1024});

  final int maxBufferBytes;
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  bool _inFrame = false;
  int _prevByte = -1;

  /// Clears any partially buffered bytes.
  void reset() {
    _buffer.clear();
    _inFrame = false;
    _prevByte = -1;
  }

  /// Feeds a raw byte chunk from the HTTP stream and returns any complete
  /// JPEG frames found in this chunk (usually 0 or 1).
  List<Uint8List> addChunk(List<int> chunk) {
    if (chunk.isEmpty) return const [];
    final frames = <Uint8List>[];

    for (var i = 0; i < chunk.length; i++) {
      final b = chunk[i];

      if (!_inFrame) {
        if (_prevByte == 0xFF && b == 0xD8) {
          _buffer.clear();
          _buffer.addByte(0xFF);
          _buffer.addByte(0xD8);
          _inFrame = true;
          _prevByte = -1;
          continue;
        }
      } else {
        _buffer.addByte(b);
        if (_prevByte == 0xFF && b == 0xD9) {
          frames.add(_buffer.takeBytes());
          _inFrame = false;
          _prevByte = -1;
          continue;
        }
        if (_buffer.length > maxBufferBytes) {
          // Guard against malformed/unbounded streams without EOI.
          reset();
          continue;
        }
      }

      _prevByte = b;
    }

    return frames;
  }
}
