import 'package:flutter/foundation.dart';

/// Cấu hình môi trường tập trung cho ứng dụng POS Nhà hàng.
/// Cho phép ghi đè qua `--dart-define=...` khi build Staging / Production.
class AppConfig {
  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://usaybsihqbymbemnqzgr.supabase.co',
  );

  static const String supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_oDIUjhTQpjEfr2qLZzDkYQ_Dhc4vYmE',
  );

  static const String aiBaseUrl = String.fromEnvironment(
    'AI_BASE_URL',
    defaultValue: 'https://module-ai-myproject.onrender.com',
  );

  static const String aiApiKey = String.fromEnvironment(
    'AI_API_KEY',
    defaultValue: '',
  );

  /// Ở bản Release (hoặc khi truyền `--dart-define=STRICT_SERVER_AUTH=true`),
  /// bắt buộc xác thực qua RPC phía server, cấm tuyệt đối đọc `PasswordHash` về client.
  static bool get strictServerAuth =>
      const bool.fromEnvironment('STRICT_SERVER_AUTH', defaultValue: false) ||
      kReleaseMode;

  /// Bật/tắt chế độ giả lập ví điện tử (chuyển `--dart-define=PAYMENT_SANDBOX=false` cho bản production).
  static const bool isPaymentSandbox = bool.fromEnvironment(
    'PAYMENT_SANDBOX',
    defaultValue: true,
  );

  // ── Cấu hình tài khoản nhận VietQR ───────────────────────────────
  static const String vietQrBankId = String.fromEnvironment(
    'VIETQR_BANK_ID',
    defaultValue: 'vietinbank',
  );

  static const String vietQrBankName = String.fromEnvironment(
    'VIETQR_BANK_NAME',
    defaultValue: 'VietinBank',
  );

  static const String vietQrAccountNo = String.fromEnvironment(
    'VIETQR_ACCOUNT_NO',
    defaultValue: '108876927706',
  );

  static const String vietQrAccountName = String.fromEnvironment(
    'VIETQR_ACCOUNT_NAME',
    defaultValue: 'TRAN PHUONG VINH',
  );

  static const String vietQrBranchName = String.fromEnvironment(
    'VIETQR_BRANCH_NAME',
    defaultValue: 'CN BA RIA - VUNG TAU - PGD XUYEN MOC',
  );

  /// Sinh URL ảnh VietQR chuẩn cho cả màn hình Thu ngân và Khách hàng.
  static String buildVietQrUrl({
    required double amount,
    required String addInfo,
    String template = 'compact',
  }) {
    final safeAmount = amount < 0 ? 0 : amount.toInt();
    return Uri.https(
      'img.vietqr.io',
      '/image/$vietQrBankId-$vietQrAccountNo-$template.png',
      {
        'amount': safeAmount.toString(),
        'addInfo': addInfo,
        'accountName': vietQrAccountName,
      },
    ).toString();
  }
}
