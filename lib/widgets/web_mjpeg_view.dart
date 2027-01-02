/// Flutter Web native `<img>` MJPEG viewer for `web_video_server` streams.
///
/// Browsers render `multipart/x-mixed-replace` MJPEG natively via `<img>`,
/// whereas `package:http` `BrowserClient` (`XMLHttpRequest`) waits for EOF
/// and times out on infinite streams.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

class WebMjpegView extends StatefulWidget {
  const WebMjpegView({
    super.key,
    required this.url,
    this.onConnected,
    this.onError,
  });

  final String url;
  final VoidCallback? onConnected;
  final VoidCallback? onError;

  @override
  State<WebMjpegView> createState() => _WebMjpegViewState();
}

class _WebMjpegViewState extends State<WebMjpegView> {
  web.HTMLImageElement? _img;
  StreamSubscription<web.Event>? _loadSub;
  StreamSubscription<web.Event>? _errorSub;

  void _attach(web.HTMLImageElement img) {
    _loadSub?.cancel();
    _errorSub?.cancel();
    _img = img;
    img.style
      ..width = '100%'
      ..height = '100%'
      ..objectFit = 'contain'
      ..display = 'block'
      ..pointerEvents = 'none';
    img.alt = 'TrackMate live camera';
    _loadSub = img.onLoad.listen((_) {
      if (mounted) widget.onConnected?.call();
    });
    _errorSub = img.onError.listen((_) {
      if (mounted) widget.onError?.call();
    });
    img.src = widget.url;
  }

  @override
  void didUpdateWidget(covariant WebMjpegView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _img?.src = widget.url;
    }
  }

  @override
  void dispose() {
    _loadSub?.cancel();
    _loadSub = null;
    _errorSub?.cancel();
    _errorSub = null;
    final img = _img;
    _img = null;
    if (img != null) {
      // Setting src to empty string closes the underlying MJPEG TCP stream immediately.
      img.src = '';
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView.fromTagName(
      tagName: 'img',
      onElementCreated: (Object element) {
        _attach(element as web.HTMLImageElement);
      },
    );
  }
}
