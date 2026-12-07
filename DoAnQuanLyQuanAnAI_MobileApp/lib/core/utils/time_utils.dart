/// Tiện ích chuẩn hóa thời gian UTC <-> Local nhất quán giữa ứng dụng và Supabase PostgreSQL.
class TimeUtils {
  static final RegExp _tzSuffixRegex = RegExp(r'(Z|[+-]\d{2}:?\d{2})$');

  /// Chuỗi ISO-8601 UTC của thời điểm hiện tại để ghi xuống DB.
  static String nowUtcIso() => DateTime.now().toUtc().toIso8601String();

  /// Chuyển đổi một đối tượng [DateTime] sang chuỗi ISO-8601 UTC.
  static String toUtcIso(DateTime dt) => dt.toUtc().toIso8601String();

  /// Parse mốc thời gian từ server (hỗ trợ cả chuỗi có 'Z', offset '+HH:MM'
  /// và chuỗi `timestamp without time zone` naive lưu theo UTC) sang giờ địa phương.
  static DateTime parseServerToLocal(dynamic raw, {DateTime? fallback}) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty) return fallback ?? DateTime.now();

    final normalized = _tzSuffixRegex.hasMatch(s) ? s : '${s}Z';
    final parsed = DateTime.tryParse(normalized);
    if (parsed == null) return fallback ?? DateTime.now();
    return parsed.toLocal();
  }

  /// Tương tự [parseServerToLocal] nhưng trả về `null` nếu đầu vào rỗng hoặc không hợp lệ.
  static DateTime? tryParseServerToLocal(dynamic raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty) return null;

    final normalized = _tzSuffixRegex.hasMatch(s) ? s : '${s}Z';
    return DateTime.tryParse(normalized)?.toLocal();
  }
}
