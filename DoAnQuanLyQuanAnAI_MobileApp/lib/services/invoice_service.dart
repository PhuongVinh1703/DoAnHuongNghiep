import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:doanquanlyquananai_mobileapp/config/app_config.dart';
import 'package:doanquanlyquananai_mobileapp/core/network/api_response.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/time_utils.dart';
import 'package:doanquanlyquananai_mobileapp/models/invoice/invoice.dart';
import 'package:doanquanlyquananai_mobileapp/models/invoice/checkout_response.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:dio/dio.dart';

class InvoiceService {
  final _db = Supabase.instance.client;
  static bool _warmedUp = false;

  final _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 10),
      headers: AppConfig.aiApiKey.isNotEmpty
          ? {'X-API-Key': AppConfig.aiApiKey}
          : null,
    ),
  );

  String get _aiBaseUrl => AppConfig.aiBaseUrl;

  /// Đánh thức AI Microservice (Render cold-start) ngay khi mở ứng dụng.
  static Future<void> warmUpAiServer() async {
    if (_warmedUp) return;
    _warmedUp = true;
    try {
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
          headers: AppConfig.aiApiKey.isNotEmpty
              ? {'X-API-Key': AppConfig.aiApiKey}
              : null,
        ),
      );
      await dio.get('${AppConfig.aiBaseUrl}/health');
    } catch (_) {
      // Không chặn khởi động ứng dụng nếu AI đang ngủ hoặc mất mạng
    }
  }

  /// Lấy lịch sử hóa đơn của một khách hàng
  Future<ApiResult<List<Invoice>>> getByCustomer(
    int customerId, {
    int page = 1,
  }) async {
    try {
      final pageSize = 20;
      final from = (page - 1) * pageSize;
      final to = from + pageSize - 1;

      final res = await _db
          .from('Invoices')
          .select('*, DiningTables(TableName), Accounts(FullName)')
          .eq('CustomerId', customerId)
          .order('PaidAt', ascending: false)
          .range(from, to);

      final list = (res as List).map((e) => Invoice.fromJson(e)).toList();
      return ApiResult.success(list);
    } catch (e) {
      return ApiResult.failure('Lỗi lấy lịch sử hóa đơn: $e');
    }
  }

  /// Lấy chi tiết một hóa đơn
  Future<ApiResult<Invoice>> getById(int id) async {
    try {
      final res = await _db
          .from('Invoices')
          .select(
            '*, DiningTables(TableName), Accounts(FullName), Customers(FullName), InvoiceItems(*)',
          )
          .eq('InvoiceId', id)
          .single();
      return ApiResult.success(Invoice.fromJson(res));
    } catch (e) {
      return ApiResult.failure('Không tìm thấy hóa đơn: $e');
    }
  }

  /// Xây dựng thông báo tiếng Việt chi tiết theo từng loại bất thường
  String _buildDetailedAlertMessage({
    required int alertType,
    required double sessionDuration,
    required double discountPercent,
    required int txHour,
    required int voidCount,
    required double cancelRate,
    required double addRemoveRatio,
    required int itemsRemovedAfterConfirm,
    required double anomalyScore,
  }) {
    switch (alertType) {
      case 0: // CancelAfterPayment
        return '[Hủy món sau xác nhận] Phát hiện xóa $itemsRemovedAfterConfirm món sau khi đã gửi bếp/xác nhận đơn';
      case 2: // ExcessiveDiscount
        return '[Lạm dụng giảm giá] Áp mức chiết khấu cao bất thường (${discountPercent.toStringAsFixed(0)}%)';
      case 3: // UnusualHours
        return '[Giao dịch ngoài giờ] Thanh toán vào khung giờ bất thường (${txHour}h)';
      case 4: // FrequentCancellation
        return '[Hủy bill liên tục] Hủy món $voidCount lần, tỷ lệ hủy đơn của NV đạt ${(cancelRate * 100).toInt()}%';
      case 5: // SpeedAnomaly
        return '[Thanh toán siêu tốc] Thời gian mở bàn đến thanh toán quá nhanh (${sessionDuration.toInt()}s)';
      case 6: // AddRemoveAnomaly
        return '[Thêm/xóa món bất thường] Tỷ lệ chỉnh sửa giỏ hàng cao (${(addRemoveRatio * 100).toInt()}%)';
      default:
        return 'AI phát hiện giao dịch bất thường (Độ tin cậy: ${(anomalyScore * 100).toInt()}%)';
    }
  }

  /// Chỉ gửi phần chiết khấu thủ công / voucher sang AI (/predict),
  /// loại trừ phần bồi hoàn SLA đã có Quản lý phê duyệt trong `ServiceRecoveries`.
  static double computeManualDiscountForAi({
    required double voucherOrCampaignPercent,
    required double slaCompPercent,
    required bool hasApprovedSlaRecovery,
  }) {
    final safeManual =
        voucherOrCampaignPercent < 0 ? 0.0 : voucherOrCampaignPercent;
    if (hasApprovedSlaRecovery) {
      return safeManual;
    }
    if (safeManual > 0) return safeManual;
    return slaCompPercent < 0 ? 0.0 : slaCompPercent;
  }

  /// Tính tỷ lệ hủy đơn (`cancel_rate`) của nhân viên, loại trừ toàn bộ đơn đã gộp sang đơn khác
  /// (qua cột `MergedIntoOrderId` hoặc tag `[MERGED_INTO:...]` trong `Note`).
  static double computeCancelRate(List<Map<String, dynamic>> orders) {
    final nonMergedOrders = orders.where((o) {
      if (o['MergedIntoOrderId'] != null) return false;
      if (AiTracker.extractMergedIntoOrderId(o['Note']?.toString()) != null) {
        return false;
      }
      return true;
    }).toList();
    if (nonMergedOrders.isEmpty) return 0.0;
    final cancelledCount =
        nonMergedOrders.where((o) => o['Status'] == 2).length;
    return cancelledCount / nonMergedOrders.length;
  }

  /// Thanh toán hóa đơn (gọi RPC checkout_order + phát hiện hành vi gian lận qua AI Module + Hybrid Fallback)
  Future<ApiResult<CheckoutResponse>> checkout({
    required int orderId,
    required int accountId,
    required int tableId,
    required int paymentMethod,
    required AiTracker tracker,
    int? customerId,
    String? voucherCode,
    String? discountCampaignCode,
    double? appliedDiscountPercent,
    double vatPercent = 8.0,
    bool allowPendingDamage = false,
  }) async {
    try {
      // 1. Lấy thông tin order mở trước để làm dữ liệu đầu vào cho AI
      DateTime openedAt = DateTime.now();
      int numItemsOrdered = 0;
      String? orderNote;
      int? orderAccountId;
      double orderSlaComp = 0.0;
      int orderMergeSplitCount = 0;
      try {
        Map<String, dynamic>? orderInfo;
        try {
          orderInfo = await _db
              .from('Orders')
              .select(
                'OpenedAt, Note, AccountId, SlaCompPercent, MergeSplitCount, OrderItems(Quantity, IsDeleted)',
              )
              .eq('OrderId', orderId)
              .eq('Status', 0)
              .maybeSingle();
        } on PostgrestException catch (pe) {
          if (pe.code == '42703' || pe.code == 'PGRST204') {
            orderInfo = await _db
                .from('Orders')
                .select(
                  'OpenedAt, Note, AccountId, OrderItems(Quantity, IsDeleted)',
                )
                .eq('OrderId', orderId)
                .eq('Status', 0)
                .maybeSingle();
          } else {
            rethrow;
          }
        }

        if (orderInfo != null) {
          orderNote = orderInfo['Note']?.toString();
          orderAccountId = (orderInfo['AccountId'] as num?)?.toInt();
          orderSlaComp =
              (orderInfo['SlaCompPercent'] as num?)?.toDouble() ??
              AiTracker.extractSlaCompPercent(orderNote);
          orderMergeSplitCount =
              (orderInfo['MergeSplitCount'] as num?)?.toInt() ?? 0;
          openedAt = TimeUtils.parseServerToLocal(orderInfo['OpenedAt']);
          final items = orderInfo['OrderItems'] as List? ?? [];
          numItemsOrdered = items
              .where((item) => item['IsDeleted'] != true)
              .fold<int>(
                0,
                (sum, item) => sum + ((item['Quantity'] as num?)?.toInt() ?? 0),
              );
        }
      } catch (_) {}

      // Đồng bộ AiTracker từ Orders.Note với tracker hiện tại của quầy
      final effectiveTracker = AiTracker.mergeFromOrderNote(
        orderNote,
        tracker,
        openedAt: openedAt,
      );

      // 2. Thực thi RPC checkout trong 1 transaction ACID (ưu tiên chữ ký 9 tham số mới)
      final baseParams = {
        'p_order_id': orderId,
        'p_account_id': accountId,
        'p_table_id': tableId,
        'p_payment_method': paymentMethod,
        'p_vat_percent': vatPercent,
        'p_customer_id': customerId,
        'p_voucher_code': voucherCode,
        'p_discount_campaign_code': discountCampaignCode,
      };
      dynamic res;
      try {
        res = await _db.rpc(
          'checkout_order',
          params: {
            ...baseParams,
            'p_allow_pending_damage': allowPendingDamage,
          },
        );
      } on PostgrestException catch (pe) {
        final msg = pe.message.toLowerCase();
        if (pe.code == 'PGRST202' ||
            pe.code == '42883' ||
            msg.contains('could not find the function')) {
          res = await _db.rpc('checkout_order', params: baseParams);
        } else {
          rethrow;
        }
      }

      var checkoutResponse = CheckoutResponse.fromJson(
        res as Map<String, dynamic>,
      );

      // 2B. Đóng OrderTables & giải phóng toàn bộ bàn phụ đã gộp vào đơn này (hỗ trợ cả Note tag lẫn RPC merge_orders)
      final mergedTableSet = AiTracker.extractMergedTableIds(orderNote)
          .where((id) => id != tableId)
          .toSet();
      try {
        final otRows = await _db
            .from('OrderTables')
            .select('TableId')
            .eq('OrderId', orderId)
            .isFilter('LeftAt', null);
        for (final r in (otRows as List)) {
          final tid = (r['TableId'] as num?)?.toInt();
          if (tid != null && tid != tableId) {
            mergedTableSet.add(tid);
          }
        }
        await _db
            .from('OrderTables')
            .update({'LeftAt': TimeUtils.nowUtcIso()})
            .eq('OrderId', orderId)
            .isFilter('LeftAt', null);
      } catch (_) {}

      if (mergedTableSet.isNotEmpty) {
        final tablesToFree = <int>[];
        for (final tid in mergedTableSet) {
          bool stillOccupied = false;
          try {
            final openDirect = await _db
                .from('Orders')
                .select('OrderId')
                .eq('TableId', tid)
                .eq('Status', 0)
                .limit(1);
            if ((openDirect as List).isNotEmpty) stillOccupied = true;
            if (!stillOccupied) {
              final openViaOt = await _db
                  .from('OrderTables')
                  .select('OrderId, Orders!inner(Status)')
                  .eq('TableId', tid)
                  .isFilter('LeftAt', null)
                  .eq('Orders.Status', 0)
                  .limit(1);
              if ((openViaOt as List).isNotEmpty) stillOccupied = true;
            }
          } catch (_) {}
          if (!stillOccupied) tablesToFree.add(tid);
        }
        if (tablesToFree.isNotEmpty) {
          try {
            await _db
                .from('DiningTables')
                .update({'Status': 0})
                .inFilter('TableId', tablesToFree);
          } catch (_) {}
        }
      }

      // 3. Phân tích hành vi gian lận (Ưu tiên gọi AI Microservice -> Fallback Luật thép khi AI offline)
      bool hasApprovedSlaRecovery = false;
      try {
        double manualDiscountPercent = appliedDiscountPercent ?? 0.0;
        if (appliedDiscountPercent == null) {
          if (discountCampaignCode != null && discountCampaignCode.isNotEmpty) {
            final campRes = await _db
                .from('DiscountCampaigns')
                .select('DiscountPercent')
                .eq('Code', discountCampaignCode.toUpperCase())
                .maybeSingle();
            if (campRes != null && campRes['DiscountPercent'] != null) {
              manualDiscountPercent =
                  (campRes['DiscountPercent'] as num).toDouble();
            }
          } else if (voucherCode != null && voucherCode.isNotEmpty) {
            final vouRes = await _db
                .from('CustomerVouchers')
                .select('DiscountPercent')
                .eq('Code', voucherCode)
                .maybeSingle();
            if (vouRes != null && vouRes['DiscountPercent'] != null) {
              manualDiscountPercent =
                  (vouRes['DiscountPercent'] as num).toDouble();
            }
          }
        }

        // Kiểm tra bồi hoàn SLA đã được Quản lý phê duyệt trong ServiceRecoveries
        try {
          final slaRows = await _db
              .from('ServiceRecoveries')
              .select('RecoveryId')
              .eq('OrderId', orderId)
              .eq('RecoveryType', 'DISCOUNT_PCT')
              .not('ApprovedBy', 'is', null)
              .limit(1);
          hasApprovedSlaRecovery = (slaRows as List).isNotEmpty;
        } catch (_) {}

        final double discountPercent = computeManualDiscountForAi(
          voucherOrCampaignPercent: manualDiscountPercent,
          slaCompPercent: orderSlaComp,
          hasApprovedSlaRecovery: hasApprovedSlaRecovery,
        );

        final sessionDuration = DateTime.now()
            .toUtc()
            .difference(openedAt.toUtc())
            .inSeconds
            .toDouble()
            .clamp(0.0, 86400.0 * 7);
        final currentHour = DateTime.now().hour;

        final targetStaffId = orderAccountId ?? accountId;
        double cancelRate = effectiveTracker.cancelRate;
        if (cancelRate == 0.0) {
          try {
            List<dynamic> ordersList;
            try {
              ordersList = await _db
                  .from('Orders')
                  .select('Status, Note, MergedIntoOrderId')
                  .eq('AccountId', targetStaffId);
            } on PostgrestException catch (pe) {
              if (pe.code == '42703' || pe.code == 'PGRST204') {
                ordersList = await _db
                    .from('Orders')
                    .select('Status, Note')
                    .eq('AccountId', targetStaffId);
              } else {
                rethrow;
              }
            }
            cancelRate = computeCancelRate(
              ordersList
                  .map((e) => Map<String, dynamic>.from(e as Map))
                  .toList(),
            );
          } catch (_) {}
        }

        final mergeSplitCount = math.max(
          orderMergeSplitCount,
          AiTracker.extractMergeSplitCount(orderNote),
        );
        final payload = {
          'staff_id': targetStaffId.toString(),
          'session_duration': sessionDuration,
          'num_items_ordered': numItemsOrdered,
          'transaction_hour': currentHour.toDouble(),
          'checkout_time_sec': effectiveTracker.checkoutTimeSec,
          'void_count': effectiveTracker.voidCount,
          'discount_percent': discountPercent,
          'add_remove_ratio': effectiveTracker.addRemoveRatio,
          'items_removed_after_confirm':
              effectiveTracker.itemsRemovedAfterConfirm,
          'cancel_rate': cancelRate,
          'merge_split_count': mergeSplitCount,
        };

        bool aiResponded = false;
        bool isAnomaly = false;
        double anomalyScore = 0.0;
        String riskLevel = 'LOW';
        int alertType = 1;
        String? detectedTypeStr;
        String alertMessage = '';

        String classifyRisk(double score, {required bool anomaly}) {
          if (!anomaly) return 'LOW';
          if (score >= 0.75) return 'HIGH';
          if (score >= 0.50) return 'MEDIUM';
          return 'LOW';
        }

        // Bước 3A: Gọi trực tiếp AI Microservice (/predict) để chạy mô hình Random Forest + Hybrid Rules
        try {
          final aiRes = await _dio.post('$_aiBaseUrl/predict', data: payload);
          if (aiRes.statusCode == 200 && aiRes.data != null) {
            aiResponded = true;
            isAnomaly = aiRes.data['is_anomaly'] == true;
            anomalyScore =
                (aiRes.data['anomaly_score'] as num? ?? 0.0).toDouble();
            riskLevel = classifyRisk(anomalyScore, anomaly: isAnomaly);

            if (isAnomaly) {
              final anomalies = aiRes.data['anomalies'] as List?;
              if (anomalies != null && anomalies.isNotEmpty) {
                final firstAnomaly = anomalies.first as Map?;
                final typeStr = firstAnomaly?['type']?.toString();
                detectedTypeStr = typeStr;
                if (typeStr == 'CancelAfterPayment') {
                  alertType = 0;
                } else if (typeStr == 'ExcessiveDiscount') {
                  alertType = 2;
                } else if (typeStr == 'UnusualHours') {
                  alertType = 3;
                } else if (typeStr == 'FrequentCancellation') {
                  alertType = 4;
                } else if (typeStr == 'SpeedAnomaly') {
                  alertType = 5;
                } else if (typeStr == 'AddRemoveAnomaly') {
                  alertType = 6;
                } else {
                  alertType = 1;
                }
              }
              alertMessage = _buildDetailedAlertMessage(
                alertType: alertType,
                sessionDuration: sessionDuration,
                discountPercent: discountPercent,
                txHour: currentHour,
                voidCount: effectiveTracker.voidCount,
                cancelRate: cancelRate,
                addRemoveRatio: effectiveTracker.addRemoveRatio,
                itemsRemovedAfterConfirm:
                    effectiveTracker.itemsRemovedAfterConfirm,
                anomalyScore: anomalyScore,
              );
            }
          }
        } catch (aiErr) {
          if (kDebugMode) {
            print('AI Microservice đang ngoại tuyến hoặc khởi động lại, dùng bộ Luật thép dự phòng: $aiErr');
          }
        }

        // Bước 3B: Bộ Luật thép dự phòng (Safety Net) — CHỈ chạy khi AI Microservice offline/timeout
        if (!aiResponded) {
          final candidates = <Map<String, dynamic>>[];

          if (effectiveTracker.itemsRemovedAfterConfirm > 0) {
            final rac = effectiveTracker.itemsRemovedAfterConfirm;
            final s = (0.92 + 0.02 * (rac > 3 ? 3 : rac)).clamp(0.0, 0.99);
            candidates.add({
              'type': 0,
              'name': 'CancelAfterPayment',
              'score': s,
            });
          }
          if (sessionDuration > 0 && sessionDuration < 120.0) {
            candidates.add({
              'type': 5,
              'name': 'SpeedAnomaly',
              'score': 0.95,
            });
          }
          if (discountPercent >= 25.0) {
            final s = (0.85 + (discountPercent - 25.0) / 500.0).clamp(0.0, 0.99);
            candidates.add({
              'type': 2,
              'name': 'ExcessiveDiscount',
              'score': s,
            });
          }
          if (currentHour < 8 || currentHour >= 23) {
            final s = (currentHour <= 4 || currentHour == 23) ? 0.92 : 0.78;
            candidates.add({
              'type': 3,
              'name': 'UnusualHours',
              'score': s,
            });
          }
          if (effectiveTracker.voidCount >= 5 && cancelRate >= 0.50) {
            candidates.add({
              'type': 4,
              'name': 'FrequentCancellation',
              'score': 0.90,
            });
          }
          if (effectiveTracker.addRemoveRatio >= 0.70) {
            candidates.add({
              'type': 6,
              'name': 'AddRemoveAnomaly',
              'score': 0.85,
            });
          }
          if (mergeSplitCount >= 4) {
            candidates.add({
              'type': 1,
              'name': 'GeneralAnomaly',
              'score': 0.78,
            });
          }

          if (candidates.isNotEmpty) {
            candidates.sort(
              (a, b) => (b['score'] as double).compareTo(a['score'] as double),
            );
            final top = candidates.first;
            isAnomaly = true;
            anomalyScore = top['score'] as double;
            alertType = top['type'] as int;
            detectedTypeStr = top['name'] as String;
            riskLevel = classifyRisk(anomalyScore, anomaly: true);

            alertMessage = _buildDetailedAlertMessage(
              alertType: alertType,
              sessionDuration: sessionDuration,
              discountPercent: discountPercent,
              txHour: currentHour,
              voidCount: effectiveTracker.voidCount,
              cancelRate: cancelRate,
              addRemoveRatio: effectiveTracker.addRemoveRatio,
              itemsRemovedAfterConfirm:
                  effectiveTracker.itemsRemovedAfterConfirm,
              anomalyScore: anomalyScore,
            );
          }
        }

        if (isAnomaly) {
          final detailJson = jsonEncode({
            'invoiceNo': checkoutResponse.invoiceNo,
            'riskLevel': riskLevel,
            'anomalyType': ?detectedTypeStr,
            'approved_sla_comp_percent':
                hasApprovedSlaRecovery ? orderSlaComp : 0.0,
            'features': payload,
          });

          // Gán đúng nhân sự chịu trách nhiệm:
          // Các lỗi thao tác hủy/sửa món (0, 4, 6) gắn cho nhân viên tạo/phục vụ đơn (targetStaffId);
          // Các lỗi tại khâu thanh toán/chiết khấu (2, 3, 5) gắn cho thu ngân (accountId).
          final responsibleAccountId =
              (alertType == 0 || alertType == 4 || alertType == 6)
                  ? targetStaffId
                  : accountId;

          await _db.from('Alerts').insert({
            'AccountId': responsibleAccountId,
            'OrderId': orderId,
            'AlertType': alertType,
            'Severity': (riskLevel == 'HIGH' || anomalyScore >= 0.75) ? 2 : 1,
            'Message': alertMessage,
            'Detail': detailJson,
            'AnomalyScore': anomalyScore,
            'IsResolved': false,
            'CreatedAt': TimeUtils.nowUtcIso(),
          });

          checkoutResponse = CheckoutResponse(
            invoiceId: checkoutResponse.invoiceId,
            invoiceNo: checkoutResponse.invoiceNo,
            totalAmount: checkoutResponse.totalAmount,
            earnedPoints: checkoutResponse.earnedPoints,
            aiAlert: AiAlertSummary(
              isAnomaly: true,
              anomalyScore: anomalyScore,
              riskLevel: riskLevel,
            ),
          );
        }
      } catch (e) {
        if (kDebugMode) {
          print('Lỗi ghi nhận cảnh báo AI: $e');
        }
      }

      return ApiResult.success(checkoutResponse);
    } catch (e) {
      return ApiResult.failure('Lỗi thanh toán hóa đơn: $e');
    }
  }
}
