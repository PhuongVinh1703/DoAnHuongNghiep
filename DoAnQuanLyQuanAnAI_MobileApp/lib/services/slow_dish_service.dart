import 'package:doanquanlyquananai_mobileapp/config/constants.dart';
import 'package:doanquanlyquananai_mobileapp/core/network/api_response.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order_item.dart';
import 'package:doanquanlyquananai_mobileapp/services/action_log_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/order_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

enum DishSlaStatus { completed, onTime, warning, overdue }

class DishSlaInfo {
  final DishSlaStatus status;
  final int elapsedMinutes;
  final int targetMinutes;
  final int overdueMinutes;

  const DishSlaInfo({
    required this.status,
    required this.elapsedMinutes,
    required this.targetMinutes,
    required this.overdueMinutes,
  });

  bool get isOverdue => status == DishSlaStatus.overdue;
  bool get isWarningOrOverdue =>
      status == DishSlaStatus.warning || status == DishSlaStatus.overdue;
}

class SlowDishService {
  final _db = Supabase.instance.client;
  final _orderSvc = OrderService();
  final _logSvc = ActionLogService();

  /// SLA chuẩn theo danh mục món ăn (phút)
  static int targetMinutesForCategory(int? categoryId) {
    switch (categoryId) {
      case 6: // Nước uống
      case 7: // Tráng miệng
        return 8;
      case 4: // Salad & Khai vị
        return 10;
      case 2: // Lẩu & Nướng
      case 3: // Hải sản
        return 20;
      default: // Món chính, Cơm & Mì, ...
        return 15;
    }
  }

  /// Đánh giá trạng thái SLA của 1 món trong đơn
  static DishSlaInfo evaluateItemSla(
    OrderItem item, {
    DateTime? orderOpenedAt,
    DateTime? now,
  }) {
    final target = targetMinutesForCategory(item.categoryId);
    if (item.isDone || item.isDamageFee || item.isDeleted) {
      return DishSlaInfo(
        status: DishSlaStatus.completed,
        elapsedMinutes: 0,
        targetMinutes: target,
        overdueMinutes: 0,
      );
    }

    final refNow = now ?? DateTime.now();
    final start = item.addedAt ?? orderOpenedAt ?? refNow;
    final elapsed =
        refNow.toUtc().difference(start.toUtc()).inMinutes.clamp(0, 10000);
    final warningThreshold = (target * 0.8).floor();

    if (elapsed > target) {
      return DishSlaInfo(
        status: DishSlaStatus.overdue,
        elapsedMinutes: elapsed,
        targetMinutes: target,
        overdueMinutes: elapsed - target,
      );
    }
    if (elapsed >= warningThreshold) {
      return DishSlaInfo(
        status: DishSlaStatus.warning,
        elapsedMinutes: elapsed,
        targetMinutes: target,
        overdueMinutes: 0,
      );
    }
    return DishSlaInfo(
      status: DishSlaStatus.onTime,
      elapsedMinutes: elapsed,
      targetMinutes: target,
      overdueMinutes: 0,
    );
  }

  /// Phục vụ bấm "Hối bếp" -> gắn tag [URGE] lên món và đẩy lên đầu màn hình KDS
  Future<ApiResult<void>> urgeItem({
    required int orderId,
    required OrderItem item,
    required int accountId,
  }) async {
    try {
      final nextNote = AiTracker.setItemUrged(item.note, true);
      final res = await _orderSvc.updateOrderItemStatus(
        orderItemId: item.orderItemId,
        itemStatus: item.effectiveItemStatus,
        updatedNote: nextNote,
        isUrged: true,
        updateStatusTimestamp: false,
      );
      if (!res.isSuccess) return res;

      await _logSvc.logAction(
        accountId: accountId,
        actionType: ActionLogType.urgeKitchen,
        orderId: orderId,
        details: {
          'orderItemId': item.orderItemId,
          'itemName': item.itemName,
          'summary': 'Hối bếp món chậm: ${item.itemName} (Đơn #$orderId)',
        },
      );
      return ApiResult.success(null);
    } catch (e) {
      return ApiResult.failure('Lỗi gửi nhắc bếp: $e');
    }
  }

  /// Hủy món quá SLA không tính tiền và KHÔNG cộng vào chỉ số hủy gian lận (AiTracker)
  Future<ApiResult<OrderModel>> cancelOverdueItemWithoutPenalty({
    required int orderId,
    required OrderItem item,
    required int accountId,
    required String reason,
  }) async {
    try {
      final orderCheck = await _db
          .from('Orders')
          .select('Status')
          .eq('OrderId', orderId)
          .maybeSingle();
      if (orderCheck == null || orderCheck['Status'] != 0) {
        return ApiResult.failure('Đơn hàng đã đóng, không thể hủy món.');
      }

      final clean = AiTracker.cleanDisplayNote(item.note);
      final markedNote =
          '${clean.isEmpty ? '' : '$clean '}${AiTracker.itemSlowCompTag}'.trim();

      await _db
          .from('OrderItems')
          .update({'IsDeleted': true, 'Note': markedNote})
          .eq('OrderItemId', item.orderItemId);

      try {
        await _db.from('ServiceRecoveries').insert({
          'OrderId': orderId,
          'OrderItemId': item.orderItemId,
          'RecoveryType': 'CANCEL_NO_PENALTY',
          'DiscountPercent': 0,
          'Reason': reason.isEmpty ? 'Khách hủy do lên món chậm' : reason,
          'CreatedBy': accountId,
        });
      } catch (_) {}

      await _logSvc.logAction(
        accountId: accountId,
        actionType: ActionLogType.slowDishRecovery,
        orderId: orderId,
        details: {
          'recoveryType': 'CANCEL_NO_PENALTY',
          'orderItemId': item.orderItemId,
          'itemName': item.itemName,
          'reason': reason,
          'summary':
              'Hủy miễn phí món trễ "${item.itemName}" (Đơn #$orderId): $reason',
        },
      );

      return await _orderSvc.getOrderById(orderId);
    } catch (e) {
      return ApiResult.failure('Lỗi hủy món quá hạn: $e');
    }
  }

  /// Áp mức giảm giá bồi hoàn phục vụ trễ ([SLACOMP:x]) vào đơn hàng.
  /// - Nhân viên thường: tối đa 10%. Trên 10% (tối đa 50%) bắt buộc Quản lý / Chủ quán duyệt.
  Future<ApiResult<OrderModel>> applyServiceRecoveryDiscount({
    required int orderId,
    required double discountPercent,
    required String reason,
    required int accountId,
    required int userRole,
    int? approvedByManagerId,
  }) async {
    if (discountPercent <= 0) {
      return ApiResult.failure('Phần trăm bồi hoàn phải lớn hơn 0%.');
    }
    final isManagerOrOwner =
        userRole == AppConstants.roleOwner || userRole == AppConstants.roleManager;
    final hasManagerApproval = isManagerOrOwner || approvedByManagerId != null;
    if (!hasManagerApproval) {
      return ApiResult.failure(
        'Mức bồi hoàn giảm giá SLA cần Quản lý hoặc Chủ quán phê duyệt.',
      );
    }
    final cappedPct = discountPercent.clamp(1.0, 50.0);
    final effectiveApproverId = approvedByManagerId ?? accountId;

    try {
      final patched = await _orderSvc.patchOrderNote(
        orderId,
        slaCompPercent: cappedPct,
      );
      if (!patched.isSuccess) return patched;

      try {
        await _db.from('ServiceRecoveries').insert({
          'OrderId': orderId,
          'RecoveryType': 'DISCOUNT_PCT',
          'DiscountPercent': cappedPct,
          'Reason': reason,
          'ApprovedBy': effectiveApproverId,
          'CreatedBy': accountId,
        });
      } catch (_) {}

      await _logSvc.logAction(
        accountId: accountId,
        actionType: ActionLogType.slowDishRecovery,
        orderId: orderId,
        details: {
          'recoveryType': 'DISCOUNT_PCT',
          'discountPercent': cappedPct,
          'approvedBy': effectiveApproverId,
          'reason': reason,
          'summary':
              'Bồi hoàn lên món chậm -${cappedPct.toStringAsFixed(0)}% cho Đơn #$orderId: $reason',
        },
      );

      // Giám sát AI: nếu 1 nhân viên áp bồi hoàn quá >= 3 lần trong 24h -> cảnh báo lạm dụng
      try {
        final sinceUtc = DateTime.now()
            .subtract(const Duration(hours: 24))
            .toUtc()
            .toIso8601String();
        final recent = await _db
            .from('ActionLogs')
            .select('LogId')
            .eq('AccountId', accountId)
            .eq('ActionType', ActionLogType.slowDishRecovery)
            .gte('Timestamp', sinceUtc);
        if ((recent as List).length >= 3) {
          await _db.from('Alerts').insert({
            'AccountId': accountId,
            'OrderId': orderId,
            'AlertType': 2,
            'Severity': 2,
            'Message':
                '[Lạm dụng bồi hoàn] NV #$accountId áp dụng xử lý món chậm ${recent.length} lần trong 24h',
            'AnomalyScore': 0.82,
            'IsResolved': false,
            'CreatedAt': DateTime.now().toUtc().toIso8601String(),
          });
        }
      } catch (_) {}

      return patched;
    } catch (e) {
      return ApiResult.failure('Lỗi áp dụng bồi hoàn: $e');
    }
  }
}
