import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Tự động kích hoạt đồng bộ lại dữ liệu (re-sync) khi:
/// 1. Mạng chuyển từ mất kết nối (`ConnectivityResult.none`) sang có mạng trở lại.
/// 2. Ứng dụng quay lại foreground (`AppLifecycleState.resumed`).
/// 3. Kênh Supabase Realtime kết nối lại sau trạng thái lỗi / timeout / closed.
class RealtimeResyncHelper with WidgetsBindingObserver {
  final VoidCallback onResync;
  final Duration debounce;

  StreamSubscription<List<ConnectivityResult>>? _connSub;
  Timer? _debounceTimer;
  bool _started = false;
  bool _wasOffline = false;
  bool _hadChannelError = false;

  RealtimeResyncHelper({
    required this.onResync,
    this.debounce = const Duration(milliseconds: 600),
  });

  void start() {
    if (_started) return;
    _started = true;
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {}

    try {
      _connSub = Connectivity().onConnectivityChanged.listen(
        _handleConnectivityChange,
        onError: (_) {},
      );
    } catch (_) {}
  }

  void _handleConnectivityChange(List<ConnectivityResult> results) {
    final isOffline =
        results.isEmpty || results.every((r) => r == ConnectivityResult.none);
    if (isOffline) {
      _wasOffline = true;
      return;
    }
    if (_wasOffline) {
      _wasOffline = false;
      _triggerDebounced();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _triggerDebounced();
    }
  }

  /// Truyền trạng thái từ `channel.subscribe((status, _) => helper.onChannelSubscribeStatus(status))`.
  void onChannelSubscribeStatus(RealtimeSubscribeStatus status) {
    if (status == RealtimeSubscribeStatus.timedOut ||
        status == RealtimeSubscribeStatus.channelError ||
        status == RealtimeSubscribeStatus.closed) {
      _hadChannelError = true;
      return;
    }
    if (status == RealtimeSubscribeStatus.subscribed && _hadChannelError) {
      _hadChannelError = false;
      _triggerDebounced();
    }
  }

  void _triggerDebounced() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounce, () {
      if (_started) {
        onResync();
      }
    });
  }

  void dispose() {
    _started = false;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _connSub?.cancel();
    _connSub = null;
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
  }
}
