import 'dart:convert';
import 'package:doanquanlyquananai_mobileapp/core/network/api_response.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class ActionLogType {
  static const int transferTable = 30;
  static const int mergeTables = 31;
  static const int splitOrder = 32;
  static const int unmergeTable = 33;
  static const int urgeKitchen = 34;
  static const int slowDishRecovery = 35;
  static const int damageReport = 36;
  static const int damageApproveReject = 37;
  static const int kitchenOutOfStock = 38;

  static String label(int type) {
    switch (type) {
      case transferTable:
        return 'Chuyển bàn';
      case mergeTables:
        return 'Gộp bàn';
      case splitOrder:
        return 'Tách bàn / Tách bill';
      case unmergeTable:
        return 'Tách bàn phụ';
      case urgeKitchen:
        return 'Hối bếp món chậm';
      case slowDishRecovery:
        return 'Bồi hoàn món chậm';
      case damageReport:
        return 'Ghi nhận hư hại tài sản';
      case damageApproveReject:
        return 'Duyệt báo cáo hư hại';
      case kitchenOutOfStock:
        return 'Bếp báo hết món / Hủy từ KDS';
      default:
        return 'Thao tác #$type';
    }
  }
}

class ActionLogEntry {
  final int logId;
  final int accountId;
  final int? orderId;
  final int? invoiceId;
  final int actionType;
  final Map<String, dynamic> details;
  final String rawDescription;
  final DateTime timestamp;
  final double? anomalyScore;
  final bool isFlagged;

  const ActionLogEntry({
    required this.logId,
    required this.accountId,
    this.orderId,
    this.invoiceId,
    required this.actionType,
    required this.details,
    required this.rawDescription,
    required this.timestamp,
    this.anomalyScore,
    this.isFlagged = false,
  });

  factory ActionLogEntry.fromJson(Map<String, dynamic> json) {
    final desc = (json['Description'] ?? json['description'] ?? '').toString();
    Map<String, dynamic> parsed = {};
    if (desc.trim().startsWith('{')) {
      try {
        final decoded = jsonDecode(desc);
        if (decoded is Map<String, dynamic>) parsed = decoded;
      } catch (_) {}
    }

    final tsRaw = (json['Timestamp'] ?? json['timestamp'] ?? '').toString();
    final hasTz = tsRaw.endsWith('Z') || RegExp(r'[+-]\d{2}:?\d{2}$').hasMatch(tsRaw);
    final ts = (DateTime.tryParse(
              tsRaw.isEmpty ? '' : (hasTz ? tsRaw : '${tsRaw}Z'),
            ) ??
            DateTime.now())
        .toLocal();

    return ActionLogEntry(
      logId: (json['LogId'] ?? json['logId'] ?? 0) as int,
      accountId: (json['AccountId'] ?? json['accountId'] ?? 0) as int,
      orderId: (json['OrderId'] ?? json['orderId'] as num?)?.toInt(),
      invoiceId: (json['InvoiceId'] ?? json['invoiceId'] as num?)?.toInt(),
      actionType: (json['ActionType'] ?? json['actionType'] ?? 0) as int,
      details: parsed,
      rawDescription: desc,
      timestamp: ts,
      anomalyScore: (json['AnomalyScore'] as num?)?.toDouble(),
      isFlagged: json['IsFlagged'] == true,
    );
  }
}

class ActionLogService {
  final _db = Supabase.instance.client;

  Future<void> logAction({
    required int accountId,
    required int actionType,
    int? orderId,
    int? invoiceId,
    required Map<String, dynamic> details,
    double? anomalyScore,
    bool isFlagged = false,
  }) async {
    try {
      await _db.from('ActionLogs').insert({
        'AccountId': accountId,
        'OrderId': orderId,
        'InvoiceId': invoiceId,
        'ActionType': actionType,
        'Description': jsonEncode(details),
        'Timestamp': DateTime.now().toUtc().toIso8601String(),
        'AnomalyScore': anomalyScore,
        'IsFlagged': isFlagged,
      });
    } catch (_) {
      // Không làm gián đoạn luồng POS nếu log thất bại
    }
  }

  Future<ApiResult<List<ActionLogEntry>>> getActionLogs({
    List<int>? actionTypes,
    int limit = 100,
  }) async {
    try {
      var query = _db.from('ActionLogs').select();
      if (actionTypes != null && actionTypes.isNotEmpty) {
        query = query.inFilter('ActionType', actionTypes);
      }
      final res = await query
          .order('Timestamp', ascending: false)
          .limit(limit);
      final list = (res as List)
          .map((e) => ActionLogEntry.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      return ApiResult.success(list);
    } catch (e) {
      return ApiResult.failure('Lỗi tải nhật ký thao tác: $e');
    }
  }
}
