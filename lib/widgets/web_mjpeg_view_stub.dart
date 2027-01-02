/// Non-web stub for [WebMjpegView].
library;

import 'package:flutter/widgets.dart';

class WebMjpegView extends StatelessWidget {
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
  Widget build(BuildContext context) => const SizedBox.shrink();
}
