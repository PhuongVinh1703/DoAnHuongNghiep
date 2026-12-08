import 'dart:convert';
import 'package:doanquanlyquananai_mobileapp/config/app_config.dart';
import 'package:doanquanlyquananai_mobileapp/core/network/api_response.dart';
import 'package:doanquanlyquananai_mobileapp/core/storage/secure_storage.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/time_utils.dart';
import 'package:doanquanlyquananai_mobileapp/models/alert/alert.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:dio/dio.dart';

class AlertService {
  final _db = Supabase.instance.client;
  static final Set<int> _sendingFeedbackIds = <int>{};
  static const Set<String> _knownAnomalyClasses = {
    'CancelAfterPayment',
    'ExcessiveDiscount',
    'UnusualHours',
    'FrequentCancellation',
    'SpeedAnomaly',
    'AddRemoveAnomaly',
  };

  final _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 12),
      headers: AppConfig.aiApiKey.isNotEmpty
          ? {'X-API-Key': AppConfig.aiApiKey}
          : null,
    ),
  );

  String get _aiBaseUrl => AppConfig.aiBaseUrl;

  static String mapAlertTypeToClassName(
    int alertType, {
    String? savedAnomalyType,
    Map<String, dynamic>? features,
  }) {
    switch (alertType) {
      case 0:
        return 'CancelAfterPayment';
      case 2:
        return 'ExcessiveDiscount';
      case 3:
        return 'UnusualHours';
      case 4:
        return 'FrequentCancellation';
      case 5:
        return 'SpeedAnomaly';
      case 6:
        return 'AddRemoveAnomaly';
      case 1:
      default:
        // Không gán cứng AlertType = 1 thành SpeedAnomaly; ưu tiên loại gốc đã lưu hoặc suy diễn từ bộ đặc trưng
        if (savedAnomalyType != null &&
            _knownAnomalyClasses.contains(savedAnomalyType)) {
          return savedAnomalyType;
        }
        if (features != null) {
          final rac =
              (features['items_removed_after_confirm'] as num? ?? 0).toInt();
          final sessionSec =
              (features['session_duration'] as num? ?? 0).toDouble();
          final discountPct =
              (features['discount_percent'] as num? ?? 0).toDouble();
          final txHour = (features['transaction_hour'] as num? ?? 12).toInt();
          final voidCnt = (features['void_count'] as num? ?? 0).toInt();
          final cancelRate =
              (features['cancel_rate'] as num? ?? 0).toDouble();
          final addRemove =
              (features['add_remove_ratio'] as num? ?? 0).toDouble();

          if (rac > 0) return 'CancelAfterPayment';
          if (sessionSec > 0 && sessionSec < 120.0) return 'SpeedAnomaly';
          if (discountPct >= 25.0) return 'ExcessiveDiscount';
          if (txHour < 8 || txHour >= 23) return 'UnusualHours';
          if (voidCnt >= 5 && cancelRate >= 0.50) {
            return 'FrequentCancellation';
          }
          if (addRemove >= 0.70) return 'AddRemoveAnomaly';
        }
        return 'GeneralAnomaly';
    }
  }

  static const String _alertSelectPrimary =
      '*, Accounts:Accounts!fk_alerts_accounts(FullName), Orders(TableId, DiningTables(BranchId, TableName, Branches(BranchId, Name)))';
  static const String _alertSelectFallback =
      '*, Accounts:Accounts!AccountId(FullName), Orders(TableId, DiningTables(BranchId, TableName, Branches(BranchId, Name)))';

  Future<ApiResult<List<Alert>>> getAlerts({
    bool? resolved,
    int? severity,
    int? alertType,
    int? accountId,
    int page = 1,
  }) async {
    try {
      Future<List<dynamic>> runQuery(String selectExpr) async {
        var query = _db.from('Alerts').select(selectExpr);
        if (resolved != null) {
          query = query.eq('IsResolved', resolved);
        }
        if (severity != null) {
          query = query.eq('Severity', severity);
        }
        if (alertType != null) {
          query = query.eq('AlertType', alertType);
        }
        if (accountId != null) {
          query = query.eq('AccountId', accountId);
        }

        const pageSize = 20;
        final from = (page - 1) * pageSize;
        final to = from + pageSize - 1;
        return await query.order('CreatedAt', ascending: false).range(from, to);
      }

      List<dynamic> res;
      try {
        res = await runQuery(_alertSelectPrimary);
      } on PostgrestException catch (pe) {
        if (pe.code == 'PGRST200' || pe.code == 'PGRST201') {
          res = await runQuery(_alertSelectFallback);
        } else {
          rethrow;
        }
      }
      final list = res.map((e) => Alert.fromJson(e)).toList();
      return ApiResult.success(list);
    } catch (e) {
      return ApiResult.failure('Lỗi lấy danh sách cảnh báo: $e');
    }
  }

  Future<ApiResult<Alert>> getById(int id) async {
    try {
      Map<String, dynamic> res;
      try {
        res = await _db
            .from('Alerts')
            .select(_alertSelectPrimary)
            .eq('AlertId', id)
            .single();
      } on PostgrestException catch (pe) {
        if (pe.code == 'PGRST200' || pe.code == 'PGRST201') {
          res = await _db
              .from('Alerts')
              .select(_alertSelectFallback)
              .eq('AlertId', id)
              .single();
        } else {
          rethrow;
        }
      }
      return ApiResult.success(Alert.fromJson(res));
    } catch (e) {
      return ApiResult.failure('Không tìm thấy cảnh báo: $e');
    }
  }

  Future<ApiResult<void>> resolveAlert(int id, {String? note}) async {
    try {
      final userIdStr = await SecureStorage.getUserId();
      final resolvedBy = userIdStr != null ? int.tryParse(userIdStr) : null;
      final updateData = <String, dynamic>{
        'IsResolved': true,
        'ResolvedNote': note,
        'ResolvedAt': TimeUtils.nowUtcIso(),
      };
      if (resolvedBy != null) {
        updateData['ResolvedBy'] = resolvedBy;
      }

      await _db.from('Alerts').update(updateData).eq('AlertId', id);
      return ApiResult.success(null);
    } catch (e) {
      return ApiResult.failure('Lỗi xử lý cảnh báo: $e');
    }
  }

  Future<ApiResult<void>> sendFeedback({
    required int alertId,
    required bool isFalsePositive,
    String? note,
  }) async {
    if (_sendingFeedbackIds.contains(alertId)) {
      return ApiResult.failure('Phản hồi đang được gửi, vui lòng đợi.');
    }
    _sendingFeedbackIds.add(alertId);

    try {
      // 1. Lấy dữ liệu cảnh báo và chặn gửi trùng nếu đã xử lý / đã gửi feedback trước đó
      final alertRes = await _db
          .from('Alerts')
          .select(
            'IsResolved, ResolvedNote, AnomalyScore, AlertType, Detail, CreatedAt',
          )
          .eq('AlertId', alertId)
          .single();

      final alreadyResolved = alertRes['IsResolved'] == true;
      final prevNote = (alertRes['ResolvedNote'] ?? '').toString();
      if (alreadyResolved || prevNote.contains('[AI_FEEDBACK_SENT]')) {
        return ApiResult.failure(
          'Cảnh báo này đã được gửi phản hồi và xử lý trước đó.',
        );
      }

      final alertType = (alertRes['AlertType'] as num? ?? 1).toInt();
      final createdAt = TimeUtils.parseServerToLocal(alertRes['CreatedAt']);

      // Khởi tạo 9 features mặc định khớp với FEATURES trong predict_api.py
      Map<String, dynamic> features = {
        'session_duration': alertType == 5 ? 45.0 : 900.0,
        'num_items_ordered': 3,
        'cancel_rate': alertType == 4 ? 0.6 : 0.05,
        'transaction_hour': createdAt.hour.toDouble(),
        'checkout_time_sec': alertType == 5 ? 30.0 : 180.0,
        'void_count': alertType == 4 ? 6 : 0,
        'discount_percent': alertType == 2 ? 35.0 : 0.0,
        'add_remove_ratio': alertType == 6 ? 0.8 : 0.1,
        'items_removed_after_confirm': alertType == 0 ? 2 : 0,
      };

      String? savedAnomalyType;
      final detailStr = alertRes['Detail']?.toString();
      if (detailStr != null && detailStr.trim().startsWith('{')) {
        try {
          final parsed = jsonDecode(detailStr) as Map<String, dynamic>;
          savedAnomalyType = parsed['anomalyType']?.toString();
          if (parsed['features'] is Map<String, dynamic>) {
            final savedFeatures = parsed['features'] as Map<String, dynamic>;
            for (final key in features.keys) {
              if (savedFeatures.containsKey(key)) {
                features[key] = savedFeatures[key];
              }
            }
          }
        } catch (_) {}
      }

      final resolvedClass = mapAlertTypeToClassName(
        alertType,
        savedAnomalyType: savedAnomalyType,
        features: features,
      );

      if (!isFalsePositive && resolvedClass == 'GeneralAnomaly') {
        // Nếu cảnh báo chung (AlertType = 1) không xác định được nhãn cụ thể cho bộ phân lớp đa nhãn,
        // vẫn đánh dấu đã xử lý trên DB nhưng không bơm nhãn sai vào feedback_data.csv
        await resolveAlert(
          alertId,
          note: _composeFeedbackResolvedNote(note, isFalsePositive),
        );
        return ApiResult.success(null);
      }

      final payload = {
        'alert_id': alertId,
        'features': features,
        'actual_label': isFalsePositive ? 0 : 1,
        'actual_type': isFalsePositive ? 'Normal' : resolvedClass,
      };

      final res = await _dio.post('$_aiBaseUrl/feedback', data: payload);
      if (res.statusCode == 200) {
        // Đánh dấu IsResolved = true ngay sau khi gửi feedback thành công để chặn gửi trùng
        final userIdStr = await SecureStorage.getUserId();
        final resolvedBy = userIdStr != null ? int.tryParse(userIdStr) : null;
        final updateData = <String, dynamic>{
          'IsResolved': true,
          'ResolvedNote': _composeFeedbackResolvedNote(note, isFalsePositive),
          'ResolvedAt': TimeUtils.nowUtcIso(),
        };
        if (resolvedBy != null) {
          updateData['ResolvedBy'] = resolvedBy;
        }
        await _db
            .from('Alerts')
            .update(updateData)
            .eq('AlertId', alertId)
            .eq('IsResolved', false);
        return ApiResult.success(null);
      } else {
        return ApiResult.failure('AI service trả về mã lỗi: ${res.statusCode}');
      }
    } catch (e) {
      return ApiResult.failure('Không thể gửi phản hồi cho AI: $e');
    } finally {
      _sendingFeedbackIds.remove(alertId);
    }
  }

  static String _composeFeedbackResolvedNote(
    String? userNote,
    bool isFalsePositive,
  ) {
    final tag = isFalsePositive
        ? '[AI_FEEDBACK_SENT:FALSE_POSITIVE]'
        : '[AI_FEEDBACK_SENT:CONFIRMED]';
    final trimmed = userNote?.trim() ?? '';
    return trimmed.isEmpty ? tag : '$trimmed $tag';
  }

  Future<ApiResult<void>> triggerRetrain() async {
    try {
      final res = await _dio.post('$_aiBaseUrl/retrain');
      if (res.statusCode == 200) {
        return ApiResult.success(null);
      } else {
        return ApiResult.failure('Không thể huấn luyện lại: ${res.statusCode}');
      }
    } catch (e) {
      return ApiResult.failure('Lỗi kết nối AI service: $e');
    }
  }

  Future<ApiResult<Map<String, dynamic>>> getRetrainStatus() async {
    try {
      final res = await _dio.get('$_aiBaseUrl/retrain/status');
      if (res.statusCode == 200) {
        return ApiResult.success(res.data as Map<String, dynamic>);
      } else {
        return ApiResult.failure('Lỗi lấy trạng thái AI: ${res.statusCode}');
      }
    } catch (e) {
      return ApiResult.failure('Lỗi kết nối AI service: $e');
    }
  }

  Future<ApiResult<bool>> checkAiHealth() async {
    try {
      final res = await _dio.get('$_aiBaseUrl/health');
      final ok = res.statusCode == 200;
      return ApiResult.success(ok);
    } catch (e) {
      return ApiResult.success(false); // Offline
    }
  }
}
