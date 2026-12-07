import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';

/// Thanh cảnh báo mỏng hiển thị trên cùng ứng dụng khi thiết bị mất kết nối mạng.
/// Bọc toàn bộ lời gọi plugin trong try/catch để an toàn trong môi trường test.
class ConnectivityBanner extends StatefulWidget {
  final Widget child;

  const ConnectivityBanner({super.key, required this.child});

  @override
  State<ConnectivityBanner> createState() => _ConnectivityBannerState();
}

class _ConnectivityBannerState extends State<ConnectivityBanner> {
  StreamSubscription<List<ConnectivityResult>>? _subscription;
  bool _isOffline = false;

  @override
  void initState() {
    super.initState();
    _initConnectivity();
  }

  bool _allNone(List<ConnectivityResult> results) {
    return results.isEmpty ||
        results.every((r) => r == ConnectivityResult.none);
  }

  Future<void> _initConnectivity() async {
    try {
      final connectivity = Connectivity();
      final initial = await connectivity.checkConnectivity();
      if (mounted) {
        final offline = _allNone(initial);
        if (offline != _isOffline) {
          setState(() => _isOffline = offline);
        }
      }
      _subscription = connectivity.onConnectivityChanged.listen(
        (results) {
          if (!mounted) return;
          final offline = _allNone(results);
          if (offline != _isOffline) {
            setState(() => _isOffline = offline);
          }
        },
        onError: (_) {},
      );
    } catch (_) {
      // Không làm gián đoạn nếu platform channel không khả dụng (ví dụ widget test)
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        if (_isOffline)
          Material(
            color: const Color(0xFFB91C1C),
            child: SafeArea(
              bottom: false,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.wifi_off_rounded,
                      size: 16,
                      color: Colors.white,
                    ),
                    SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'Mất kết nối mạng — dữ liệu chưa thể đồng bộ',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        Expanded(child: widget.child),
      ],
    );
  }
}
