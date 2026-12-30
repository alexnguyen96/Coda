import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const _viewType = 'com.zarz.mornye/extension_web';

/// Builds the native view. With a `callback` it is one to sign in on a
/// website, without one it shows a page and stays there.
typedef ExtensionWebViewBuilder =
    Widget Function({
      required String? callback,
      required ValueChanged<MethodChannel> onCreated,
    });

/// The web view of this device, or null where the app has none. A test gives
/// its own.
final extensionWebViewProvider = Provider<ExtensionWebViewBuilder?>(
  (_) => Platform.isAndroid || Platform.isIOS ? _native : null,
);

Widget _native({
  required String? callback,
  required ValueChanged<MethodChannel> onCreated,
}) {
  final arguments = {'callback': ?callback};
  void created(int id) => onCreated(MethodChannel('$_viewType/$id'));
  return Platform.isAndroid
      ? AndroidView(
          viewType: _viewType,
          creationParams: arguments,
          creationParamsCodec: const StandardMessageCodec(),
          onPlatformViewCreated: created,
        )
      : UiKitView(
          viewType: _viewType,
          creationParams: arguments,
          creationParamsCodec: const StandardMessageCodec(),
          onPlatformViewCreated: created,
        );
}

/// A native web view that tells [onEvent] what happens in it.
class ExtensionWebView extends ConsumerStatefulWidget {
  const ExtensionWebView({
    super.key,
    this.callback,
    required this.onReady,
    required this.onEvent,
  });

  final String? callback;

  /// Gets the channel once the view takes calls.
  final ValueChanged<MethodChannel> onReady;
  final void Function(String name, String? value) onEvent;

  @override
  ConsumerState<ExtensionWebView> createState() => _ExtensionWebViewState();
}

class _ExtensionWebViewState extends ConsumerState<ExtensionWebView> {
  MethodChannel? _channel;

  void _created(MethodChannel channel) {
    if (!mounted) return;
    _channel = channel;
    channel.setMethodCallHandler((call) async {
      if (mounted) widget.onEvent(call.method, call.arguments as String?);
    });
    widget.onReady(channel);
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ref
          .watch(extensionWebViewProvider)
          ?.call(callback: widget.callback, onCreated: _created) ??
      const SizedBox.shrink();
}
