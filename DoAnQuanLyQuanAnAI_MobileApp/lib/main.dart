import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'package:doanquanlyquananai_mobileapp/config/app_config.dart';
import 'package:doanquanlyquananai_mobileapp/services/invoice_service.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_theme.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/connectivity_banner.dart';
import 'package:doanquanlyquananai_mobileapp/services/auth_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/locale_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/cart_provider.dart';
import 'package:doanquanlyquananai_mobileapp/l10n/app_localizations.dart';
import 'package:doanquanlyquananai_mobileapp/screens/splash_screen.dart';
import 'package:doanquanlyquananai_mobileapp/screens/login_screen.dart';
import 'package:doanquanlyquananai_mobileapp/core/storage/local_cache.dart';
import 'package:doanquanlyquananai_mobileapp/services/menu_provider.dart';
import 'package:doanquanlyquananai_mobileapp/services/table_provider.dart';
import 'package:doanquanlyquananai_mobileapp/services/dashboard_provider.dart';
import 'package:doanquanlyquananai_mobileapp/services/order_provider.dart';
import 'package:doanquanlyquananai_mobileapp/services/customer_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:doanquanlyquananai_mobileapp/services/booking_notification_provider.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Bắt lỗi toàn cục (UI & Async Isolate) tránh crash im lặng
  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    debugPrint('[FlutterError] ${details.exceptionAsString()}');
  };
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    debugPrint('[UncaughtError] $error\n$stack');
    return true;
  };

  await LocalCache.init();

  // Khởi tạo kết nối trực tiếp đến CSDL Đám mây Supabase từ AppConfig
  await Supabase.initialize(
    url: AppConfig.supabaseUrl,
    anonKey: AppConfig.supabaseAnonKey,
  );

  // Đánh thức AI Microservice ngay từ lúc mở ứng dụng (fire-and-forget)
  unawaited(InvoiceService.warmUpAiServer());
  
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  runApp(const SmartRestaurantApp());
}

class SmartRestaurantApp extends StatelessWidget {
  const SmartRestaurantApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AuthService()),
        ChangeNotifierProvider(create: (_) => LocaleService()),
        ChangeNotifierProvider(create: (_) => CartProvider()),
        ChangeNotifierProvider(create: (_) => MenuProvider()),
        ChangeNotifierProvider(create: (_) => TableProvider()),
        ChangeNotifierProvider(create: (_) => DashboardProvider()),
        ChangeNotifierProvider(create: (_) => OrderProvider()),
        ChangeNotifierProvider(create: (_) => CustomerProvider()),
        ChangeNotifierProvider(create: (_) => BookingNotificationProvider()),
      ],
      child: _AuthLogoutStateCleaner(
        child: Consumer<LocaleService>(
          builder: (context, localeService, _) {
            return MaterialApp(
              title: 'Reserve & Relish - AI Smart Restaurant POS',
              theme: AppTheme.lightTheme,
              home: const SplashScreen(),
              routes: {
                '/login': (context) => const LoginScreen(),
              },
              builder: (context, child) {
                return ConnectivityBanner(
                  child: child ?? const SizedBox.shrink(),
                );
              },
              debugShowCheckedModeBanner: false,
              locale: localeService.locale,
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Tự động xóa sạch dữ liệu phiên của tất cả các Provider khi người dùng đăng xuất
class _AuthLogoutStateCleaner extends StatefulWidget {
  final Widget child;
  const _AuthLogoutStateCleaner({required this.child});

  @override
  State<_AuthLogoutStateCleaner> createState() =>
      _AuthLogoutStateCleanerState();
}

class _AuthLogoutStateCleanerState extends State<_AuthLogoutStateCleaner> {
  AuthService? _authService;

  void _handleLogoutCleanup() {
    if (!mounted) return;
    context.read<CartProvider>().clear();
    context.read<OrderProvider>().clear();
    context.read<TableProvider>().clear();
    context.read<DashboardProvider>().clear();
    context.read<CustomerProvider>().clear();
    context.read<MenuProvider>().clear();
    context.read<BookingNotificationProvider>().clear();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextAuth = context.read<AuthService>();
    if (_authService != nextAuth) {
      _authService?.removeLogoutListener(_handleLogoutCleanup);
      _authService = nextAuth;
      _authService!.addLogoutListener(_handleLogoutCleanup);
    }
  }

  @override
  void dispose() {
    _authService?.removeLogoutListener(_handleLogoutCleanup);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
