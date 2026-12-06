import 'package:doanquanlyquananai_mobileapp/config/constants.dart';
import 'package:doanquanlyquananai_mobileapp/core/network/api_response.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/models/damage/damage_report.dart';
import 'package:doanquanlyquananai_mobileapp/services/action_log_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class AssetDamageService {
  final _db = Supabase.instance.client;
  final _logSvc = ActionLogService();

  static const String systemDamageItemName = 'Phụ thu đền bù tài sản';

  static const List<AssetTemplate> defaultAssets = [
    AssetTemplate(name: 'Ly thủy tinh', category: 'Ly/Cốc', unitCost: 35000),
    AssetTemplate(name: 'Ly rượu vang', category: 'Ly/Cốc', unitCost: 85000),
    AssetTemplate(name: 'Chén / Tô sứ', category: 'Chén/Đĩa', unitCost: 45000),
    AssetTemplate(name: 'Đĩa sứ lớn', category: 'Chén/Đĩa', unitCost: 75000),
    AssetTemplate(
      name: 'Ấm trà / Bình nước',
      category: 'Dụng cụ bàn',
      unitCost: 150000,
    ),
    AssetTemplate(
      name: 'Bếp cồn / Vỉ nướng',
      category: 'Thiết bị bàn',
      unitCost: 220000,
    ),
    AssetTemplate(
      name: 'Ghế / Bàn nội thất',
      category: 'Nội thất',
      unitCost: 350000,
    ),
  ];

  bool _isMissingTableError(PostgrestException e) {
    return e.code == 'PGRST205' ||
        e.code == '42P01' ||
        e.message.toLowerCase().contains('could not find the table');
  }

  /// Lấy danh mục tài sản (gộp bảng `RestaurantAssets` nếu đã migration + danh mục mẫu sẵn có)
  Future<List<AssetTemplate>> getAssets({int? branchId}) async {
    try {
      var q = _db.from('RestaurantAssets').select().eq('Status', 1);
      if (branchId != null) q = q.eq('BranchId', branchId);
      final rows = await q.order('Name');
      final fromDb = (rows as List)
          .map(
            (r) => AssetTemplate(
              assetId: (r['AssetId'] as num?)?.toInt(),
              name: (r['Name'] ?? '').toString(),
              category: (r['Category'] ?? 'Khác').toString(),
              unitCost: (r['UnitCost'] as num? ?? 0).toDouble(),
            ),
          )
          .toList();
      if (fromDb.isNotEmpty) return fromDb;
    } catch (_) {}
    return defaultAssets;
  }

  /// Tìm hoặc tạo MenuItem hệ thống ẩn (`IsAvailable = false`) để lưu dòng phụ thu vào `OrderItems`
  /// giúp `checkout_order` tự động cộng vào hóa đơn và tính VAT mà không phá khóa ngoại.
  Future<int> _ensureDamageMenuItemId() async {
    final existing = await _db
        .from('MenuItems')
        .select('ItemId')
        .eq('Name', systemDamageItemName)
        .limit(1)
        .maybeSingle();
    if (existing != null && existing['ItemId'] != null) {
      return (existing['ItemId'] as num).toInt();
    }

    final cat = await _db
        .from('MenuCategories')
        .select('CategoryId')
        .order('CategoryId')
        .limit(1)
        .single();
    final inserted = await _db
        .from('MenuItems')
        .insert({
          'CategoryId': cat['CategoryId'],
          'Name': systemDamageItemName,
          'Description': 'Khoản phụ thu đền bù hư hại tài sản tại bàn',
          'Price': 1000,
          'Emoji': '💥',
          'IsAvailable': false,
          'CreatedAt': DateTime.now().toUtc().toIso8601String(),
        })
        .select('ItemId')
        .single();
    return (inserted['ItemId'] as num).toInt();
  }

  /// Báo cáo hư hại tài sản.
  /// Nếu `responsibleParty == 'CUSTOMER'` và có `orderId`, tự động chèn dòng `[DAMAGE_FEE]` vào đơn hàng.
  Future<ApiResult<DamageReport>> createDamageReport({
    required int branchId,
    required String assetName,
    int? assetId,
    int? tableId,
    String? tableName,
    int? orderId,
    required int quantity,
    required double unitCost,
    required String responsibleParty,
    String? note,
    String? photoUrl,
    required int reportedBy,
    required int reporterRole,
  }) async {
    if (assetName.trim().isEmpty) {
      return ApiResult.failure('Vui lòng nhập tên tài sản bị hư hại.');
    }
    if (quantity <= 0) {
      return ApiResult.failure('Số lượng hư hại phải lớn hơn 0.');
    }
    if (unitCost < 0) {
      return ApiResult.failure('Đơn giá đền bù không được âm.');
    }

    final amount = quantity * unitCost;
    final isManagerOrOwner =
        reporterRole == AppConstants.roleOwner ||
        reporterRole == AppConstants.roleManager;
    final String status;

    try {
      if (responsibleParty == DamageCause.customer && orderId != null) {
        final orderRow = await _db
            .from('Orders')
            .select('Status')
            .eq('OrderId', orderId)
            .maybeSingle();
        if (orderRow == null || orderRow['Status'] != 0) {
          return ApiResult.failure(
            'Đơn hàng của bàn đã đóng, không thể gắn phụ thu đền bù.',
          );
        }
        final damageItemId = await _ensureDamageMenuItemId();
        final itemNote =
            'Đền bù: ${assetName.trim()} ${AiTracker.itemDamageFeeTag} ${AiTracker.itemDoneTag}';
        await _db.from('OrderItems').insert({
          'OrderId': orderId,
          'ItemId': damageItemId,
          'Quantity': quantity,
          'UnitPrice': unitCost,
          'AddedAt': DateTime.now().toUtc().toIso8601String(),
          'IsDeleted': false,
          'Note': itemNote,
        });
        status = DamageStatus.billed;
      } else {
        status = isManagerOrOwner ? DamageStatus.approved : DamageStatus.pending;
      }

      final reportKey =
          'DMG-${DateTime.now().millisecondsSinceEpoch}-$reportedBy';
      int? dbReportId;

      try {
        final inserted = await _db
            .from('DamageReports')
            .insert({
              'BranchId': branchId,
              'AssetId': assetId,
              'AssetName': assetName.trim(),
              'TableId': tableId,
              'OrderId': orderId,
              'Quantity': quantity,
              'UnitCost': unitCost,
              'Amount': amount,
              'Cause': responsibleParty,
              'ResponsibleParty': responsibleParty,
              'Note': note?.trim(),
              'PhotoUrl': photoUrl?.trim(),
              'Status': status,
              'ReportedBy': reportedBy,
              'ApprovedBy':
                  status == DamageStatus.approved ? reportedBy : null,
            })
            .select('ReportId')
            .single();
        dbReportId = (inserted['ReportId'] as num?)?.toInt();
      } on PostgrestException catch (pe) {
        if (!_isMissingTableError(pe)) rethrow;
      }

      await _logSvc.logAction(
        accountId: reportedBy,
        actionType: ActionLogType.damageReport,
        orderId: orderId,
        details: {
          'reportKey': reportKey,
          'dbReportId': dbReportId,
          'branchId': branchId,
          'assetName': assetName.trim(),
          'tableId': tableId,
          'tableName': tableName,
          'orderId': orderId,
          'quantity': quantity,
          'unitCost': unitCost,
          'amount': amount,
          'responsibleParty': responsibleParty,
          'note': note?.trim(),
          'photoUrl': photoUrl?.trim(),
          'status': status,
          'summary':
              'Hư hại ${quantity}x ${assetName.trim()} (${amount.toInt()}đ) — ${DamageCause.label(responsibleParty)}',
        },
      );

      // Giám sát AI: phát hiện nhân viên báo hư hại nội bộ bất thường (>= 4 lần / 24h)
      if (responsibleParty != DamageCause.customer) {
        try {
          final sinceUtc = DateTime.now()
              .subtract(const Duration(hours: 24))
              .toUtc()
              .toIso8601String();
          final recent = await _db
              .from('ActionLogs')
              .select('LogId')
              .eq('AccountId', reportedBy)
              .eq('ActionType', ActionLogType.damageReport)
              .gte('Timestamp', sinceUtc);
          if ((recent as List).length >= 4) {
            await _db.from('Alerts').insert({
              'AccountId': reportedBy,
              'OrderId': orderId,
              'AlertType': 1,
              'Severity': 2,
              'Message':
                  '[Hư hại tài sản bất thường] NV #$reportedBy ghi nhận ${recent.length} sự cố hư hại trong 24h',
              'AnomalyScore': 0.80,
              'IsResolved': false,
              'CreatedAt': DateTime.now().toUtc().toIso8601String(),
            });
          }
        } catch (_) {}
      }

      return ApiResult.success(
        DamageReport(
          reportKey: reportKey,
          dbReportId: dbReportId,
          branchId: branchId,
          assetName: assetName.trim(),
          tableId: tableId,
          tableName: tableName,
          orderId: orderId,
          quantity: quantity,
          unitCost: unitCost,
          amount: amount,
          responsibleParty: responsibleParty,
          note: note?.trim(),
          photoUrl: photoUrl?.trim(),
          status: status,
          reportedBy: reportedBy,
          approvedBy: status == DamageStatus.approved ? reportedBy : null,
          createdAt: DateTime.now(),
        ),
      );
    } catch (e) {
      return ApiResult.failure('Lỗi ghi nhận hư hại tài sản: $e');
    }
  }

  /// Lấy danh sách báo cáo hư hại (hợp nhất từ `DamageReports` nếu có hoặc từ `ActionLogs`)
  Future<ApiResult<List<DamageReport>>> getDamageReports({int? branchId}) async {
    try {
      // Đọc tên nhân viên để hiển thị
      final accountNames = <int, String>{};
      try {
        final accs = await _db.from('Accounts').select('AccountId, FullName');
        for (final a in (accs as List)) {
          accountNames[(a['AccountId'] as num).toInt()] =
              (a['FullName'] ?? '').toString();
        }
      } catch (_) {}

      // Thử đọc từ bảng DamageReports trước
      try {
        var q = _db.from('DamageReports').select('*, DiningTables(TableName)');
        if (branchId != null) q = q.eq('BranchId', branchId);
        final rows = await q.order('CreatedAt', ascending: false);
        final reports = (rows as List).map((r) {
          final repBy = (r['ReportedBy'] as num? ?? 0).toInt();
          final tsRaw = (r['CreatedAt'] ?? '').toString();
          final hasTz = tsRaw.endsWith('Z') ||
              RegExp(r'[+-]\d{2}:?\d{2}$').hasMatch(tsRaw);
          final dt = (DateTime.tryParse(hasTz ? tsRaw : '${tsRaw}Z') ??
                  DateTime.now())
              .toLocal();
          return DamageReport(
            reportKey: 'DB-${r['ReportId']}',
            dbReportId: (r['ReportId'] as num?)?.toInt(),
            branchId: (r['BranchId'] as num? ?? 1).toInt(),
            assetName: (r['AssetName'] ?? '').toString(),
            tableId: (r['TableId'] as num?)?.toInt(),
            tableName: (r['DiningTables'] as Map?)?['TableName']?.toString(),
            orderId: (r['OrderId'] as num?)?.toInt(),
            quantity: (r['Quantity'] as num? ?? 1).toInt(),
            unitCost: (r['UnitCost'] as num? ?? 0).toDouble(),
            amount: (r['Amount'] as num? ?? 0).toDouble(),
            responsibleParty:
                (r['ResponsibleParty'] ?? DamageCause.restaurant).toString(),
            note: r['Note']?.toString(),
            photoUrl: r['PhotoUrl']?.toString(),
            status: (r['Status'] ?? DamageStatus.pending).toString(),
            reportedBy: repBy,
            reporterName: accountNames[repBy],
            approvedBy: (r['ApprovedBy'] as num?)?.toInt(),
            reviewNote: r['ReviewNote']?.toString(),
            createdAt: dt,
          );
        }).toList();
        return ApiResult.success(reports);
      } on PostgrestException catch (pe) {
        if (!_isMissingTableError(pe)) rethrow;
      }

      // Fallback hợp nhất từ ActionLogs (loại 36: báo cáo, loại 37: duyệt/từ chối)
      final rawRes = await _logSvc.getActionLogs(
        actionTypes: const [
          ActionLogType.damageReport,
          ActionLogType.damageApproveReject,
        ],
        limit: 200,
      );
      if (!rawRes.isSuccess) {
        return ApiResult.failure(rawRes.error ?? 'Lỗi tải báo cáo hư hại.');
      }

      final reviewsByKey = <String, Map<String, dynamic>>{};
      final reportLogs = <ActionLogEntry>[];
      for (final log in rawRes.data!) {
        if (log.actionType == ActionLogType.damageApproveReject) {
          final key = log.details['reportKey']?.toString();
          if (key != null && !reviewsByKey.containsKey(key)) {
            reviewsByKey[key] = {
              'status': log.details['status']?.toString(),
              'approvedBy': log.accountId,
              'reviewNote': log.details['reviewNote']?.toString(),
            };
          }
        } else {
          reportLogs.add(log);
        }
      }

      final result = <DamageReport>[];
      for (final log in reportLogs) {
        final d = log.details;
        final bId = (d['branchId'] as num?)?.toInt() ?? 1;
        if (branchId != null && bId != branchId) continue;

        final key = d['reportKey']?.toString() ?? 'LOG-${log.logId}';
        final rev = reviewsByKey[key];
        result.add(
          DamageReport(
            reportKey: key,
            dbReportId: (d['dbReportId'] as num?)?.toInt(),
            logId: log.logId,
            branchId: bId,
            assetName: (d['assetName'] ?? 'Tài sản').toString(),
            tableId: (d['tableId'] as num?)?.toInt(),
            tableName: d['tableName']?.toString(),
            orderId: (d['orderId'] as num?)?.toInt() ?? log.orderId,
            quantity: (d['quantity'] as num? ?? 1).toInt(),
            unitCost: (d['unitCost'] as num? ?? 0).toDouble(),
            amount: (d['amount'] as num? ?? 0).toDouble(),
            responsibleParty:
                (d['responsibleParty'] ?? DamageCause.restaurant).toString(),
            note: d['note']?.toString(),
            photoUrl: d['photoUrl']?.toString(),
            status: rev?['status'] ??
                (d['status'] ?? DamageStatus.pending).toString(),
            reportedBy: log.accountId,
            reporterName: accountNames[log.accountId],
            approvedBy: rev?['approvedBy'] as int?,
            reviewNote: rev?['reviewNote'] as String?,
            createdAt: log.timestamp,
          ),
        );
      }

      return ApiResult.success(result);
    } catch (e) {
      return ApiResult.failure('Lỗi tải danh sách hư hại tài sản: $e');
    }
  }

  /// Quản lý / Chủ quán duyệt hoặc từ chối báo cáo hư hại
  Future<ApiResult<void>> reviewDamageReport({
    required DamageReport report,
    required bool approve,
    required int reviewerAccountId,
    String? reviewNote,
  }) async {
    final nextStatus = approve ? DamageStatus.approved : DamageStatus.rejected;
    try {
      if (report.dbReportId != null) {
        try {
          await _db
              .from('DamageReports')
              .update({
                'Status': nextStatus,
                'ApprovedBy': reviewerAccountId,
                'ReviewNote': reviewNote?.trim(),
                'ReviewedAt': DateTime.now().toUtc().toIso8601String(),
              })
              .eq('ReportId', report.dbReportId!);
        } on PostgrestException catch (pe) {
          if (!_isMissingTableError(pe)) rethrow;
        }
      }

      await _logSvc.logAction(
        accountId: reviewerAccountId,
        actionType: ActionLogType.damageApproveReject,
        orderId: report.orderId,
        details: {
          'reportKey': report.reportKey,
          'status': nextStatus,
          'reviewNote': reviewNote?.trim(),
          'summary':
              '${approve ? 'Duyệt' : 'Từ chối'} báo cáo hư hại "${report.assetName}" (${report.amount.toInt()}đ)',
        },
      );
      return ApiResult.success(null);
    } catch (e) {
      return ApiResult.failure('Lỗi duyệt báo cáo hư hại: $e');
    }
  }
}
