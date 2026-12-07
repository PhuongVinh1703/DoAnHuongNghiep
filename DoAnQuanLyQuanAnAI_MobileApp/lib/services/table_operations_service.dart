import 'package:doanquanlyquananai_mobileapp/core/network/api_response.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/time_utils.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order_item.dart';
import 'package:doanquanlyquananai_mobileapp/services/action_log_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/order_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class TableOperationsService {
  final _db = Supabase.instance.client;
  final _orderSvc = OrderService();
  final _logSvc = ActionLogService();

  bool _isMissingRpcError(PostgrestException e) {
    final msg = e.message.toLowerCase();
    return e.code == 'PGRST202' ||
        e.code == '42883' ||
        e.code == '404' ||
        msg.contains('could not find the function') ||
        msg.contains('does not exist') ||
        // Fallback tự động nếu RPC bản cũ trên DB thiếu cột NOT NULL "IsFlagged" khi ghi ActionLogs
        (e.code == '23502' &&
            (msg.contains('isflagged') || msg.contains('actionlogs')));
  }

  /// Chuyển bàn nguyên tử (ưu tiên RPC `transfer_table`, fallback an toàn qua Supabase REST).
  Future<ApiResult<OrderModel>> transferTable({
    required int orderId,
    required int fromTableId,
    required int toTableId,
    required int accountId,
    String? reason,
  }) async {
    if (fromTableId == toTableId) {
      return ApiResult.failure('Bàn đích phải khác bàn hiện tại.');
    }

    try {
      try {
        await _db.rpc(
          'transfer_table',
          params: {
            'p_order_id': orderId,
            'p_from_table': fromTableId,
            'p_to_table': toTableId,
            'p_account_id': accountId,
            'p_reason': reason ?? '',
          },
        );
        await _syncReservationTableTag(fromTableId, toTableId);
        return await _orderSvc.getOrderById(orderId);
      } on PostgrestException catch (pe) {
        if (!_isMissingRpcError(pe)) {
          return ApiResult.failure('Lỗi chuyển bàn: ${pe.message}');
        }
      }

      // Fallback tương thích trực tiếp DB hiện tại
      final orderRow = await _db
          .from('Orders')
          .select('OrderId, TableId, Status, Note')
          .eq('OrderId', orderId)
          .maybeSingle();
      final orderStatus = (orderRow?['Status'] as num?)?.toInt();
      final orderTableId = (orderRow?['TableId'] as num?)?.toInt();
      if (orderRow == null || orderStatus != 0) {
        return ApiResult.failure('Đơn hàng không còn ở trạng thái đang mở.');
      }
      if (orderTableId != fromTableId) {
        return ApiResult.failure('Đơn hàng không thuộc bàn nguồn đã chọn.');
      }

      final fromTbl = await _db
          .from('DiningTables')
          .select('TableId, BranchId')
          .eq('TableId', fromTableId)
          .maybeSingle();
      if (fromTbl == null) {
        return ApiResult.failure('Không tìm thấy bàn nguồn.');
      }
      final toTbl = await _db
          .from('DiningTables')
          .select('TableId, TableName, BranchId, Status, IsActive')
          .eq('TableId', toTableId)
          .maybeSingle();

      if (toTbl == null || toTbl['IsActive'] == false) {
        return ApiResult.failure('Bàn đích không tồn tại hoặc đang tạm ẩn.');
      }
      final fromBranchId = (fromTbl['BranchId'] as num?)?.toInt();
      final toBranchId = (toTbl['BranchId'] as num?)?.toInt();
      if (fromBranchId != null &&
          toBranchId != null &&
          toBranchId != fromBranchId) {
        return ApiResult.failure('Không thể chuyển bàn sang chi nhánh khác.');
      }

      final toStatus = (toTbl['Status'] as num?)?.toInt() ?? 0;
      if (toStatus == 2) {
        return ApiResult.failure('Bàn đích đang được giữ chỗ đặt trước.');
      }

      // Kiểm tra bàn đích có đang có đơn mở (trực tiếp hoặc là bàn phụ gộp) hay không
      final coveringToOrder = await _orderSvc.getOpenOrderCoveringTable(toTableId);
      if (coveringToOrder.isSuccess && coveringToOrder.data != null) {
        final blockingOrder = coveringToOrder.data!;
        if (blockingOrder.orderId != orderId) {
          if (blockingOrder.items.isNotEmpty) {
            return ApiResult.failure('Bàn đích đang có đơn hàng mở.');
          }
          // Tự động dọn đơn nháp rỗng (0 món) bị treo ở bàn đích
          await _db
              .from('Orders')
              .update({
                'Status': 2,
                'ClosedAt': TimeUtils.nowUtcIso(),
              })
              .eq('OrderId', blockingOrder.orderId)
              .eq('Status', 0);
        }
      }

      // Khóa chiếm bàn đích nguyên tử
      List<dynamic> claimed;
      if (toStatus == 0) {
        claimed = await _db
            .from('DiningTables')
            .update({'Status': 1})
            .eq('TableId', toTableId)
            .eq('Status', 0)
            .select('TableId') as List<dynamic>;
      } else {
        // Trường hợp DB bị treo Status=1 hoặc NULL dù không có đơn mở nào
        claimed = await _db
            .from('DiningTables')
            .update({'Status': 1})
            .eq('TableId', toTableId)
            .select('TableId') as List<dynamic>;
      }
      if (claimed.isEmpty) {
        return ApiResult.failure('Bàn đích vừa được bàn khác chiếm dụng.');
      }

      // Nếu toTableId tình cờ nằm trong danh sách bàn gộp của chính đơn này thì gỡ ra
      final currentNote = orderRow['Note']?.toString();
      final currentMerged = AiTracker.extractMergedTableIds(currentNote);
      final orderUpdate = <String, dynamic>{'TableId': toTableId};
      if (currentMerged.contains(toTableId)) {
        final nextMerged = currentMerged.where((id) => id != toTableId).toList();
        orderUpdate['Note'] = AiTracker.buildUpdatedNote(
          currentNote: currentNote,
          mergedTableIds: nextMerged,
        );
      }

      // Cập nhật Order sang bàn mới (giữ nguyên OpenedAt để không sai session_duration AI)
      try {
        final updatedOrderRows = await _db
            .from('Orders')
            .update(orderUpdate)
            .eq('OrderId', orderId)
            .eq('Status', 0)
            .select('OrderId') as List<dynamic>;
        if (updatedOrderRows.isEmpty) {
          await _db
              .from('DiningTables')
              .update({'Status': toStatus})
              .eq('TableId', toTableId);
          return ApiResult.failure('Đơn hàng đã thay đổi trạng thái, không thể chuyển bàn.');
        }
      } catch (e) {
        await _db
            .from('DiningTables')
            .update({'Status': toStatus})
            .eq('TableId', toTableId);
        rethrow;
      }

      // Dọn đơn nháp rỗng (nếu có) và giải phóng bàn cũ nếu không còn đơn mở có món nào
      final remainingFromOpen = await _db
          .from('Orders')
          .select('OrderId, OrderItems(OrderItemId, IsDeleted)')
          .eq('TableId', fromTableId)
          .eq('Status', 0) as List<dynamic>;

      bool hasActiveOrderOnFrom = false;
      for (final row in remainingFromOpen) {
        if (row is! Map) continue;
        final items = (row['OrderItems'] as List? ?? [])
            .where((i) => i is Map && i['IsDeleted'] != true)
            .toList();
        if (items.isEmpty) {
          await _db
              .from('Orders')
              .update({
                'Status': 2,
                'ClosedAt': TimeUtils.nowUtcIso(),
              })
              .eq('OrderId', row['OrderId'])
              .eq('Status', 0);
        } else {
          hasActiveOrderOnFrom = true;
        }
      }

      if (!hasActiveOrderOnFrom) {
        await _db
            .from('DiningTables')
            .update({'Status': 0})
            .eq('TableId', fromTableId);
      }

      await _syncReservationTableTag(
        fromTableId,
        toTableId,
        toTableName: toTbl['TableName']?.toString(),
      );

      await _logSvc.logAction(
        accountId: accountId,
        actionType: ActionLogType.transferTable,
        orderId: orderId,
        details: {
          'action': 'TRANSFER',
          'fromTableId': fromTableId,
          'toTableId': toTableId,
          'toTableName': toTbl['TableName'],
          'reason': reason ?? '',
          'summary':
              'Chuyển đơn #$orderId từ bàn #$fromTableId sang ${toTbl['TableName'] ?? 'Bàn #$toTableId'}',
        },
      );

      return await _orderSvc.getOrderById(orderId);
    } catch (e) {
      return ApiResult.failure('Lỗi chuyển bàn: $e');
    }
  }

  Future<void> _syncReservationTableTag(
    int fromTableId,
    int toTableId, {
    String? toTableName,
  }) async {
    try {
      String? resolvedName = toTableName;
      if (resolvedName == null) {
        final tbl = await _db
            .from('DiningTables')
            .select('TableName')
            .eq('TableId', toTableId)
            .maybeSingle();
        resolvedName = tbl?['TableName']?.toString() ?? 'Bàn $toTableId';
      }
      final resList = await _db
          .from('Reservations')
          .select('ReservationId, ManagerNote')
          .eq('Status', 1)
          .ilike('ManagerNote', '%[TABLE:$fromTableId|%');

      for (final row in (resList as List)) {
        final oldNote = (row['ManagerNote'] ?? '').toString();
        final newNote = oldNote.replaceAll(
          RegExp('\\[TABLE:$fromTableId\\|[^\\]]+\\]'),
          '[TABLE:$toTableId|$resolvedName]',
        );
        await _db
            .from('Reservations')
            .update({'ManagerNote': newNote})
            .eq('ReservationId', row['ReservationId']);
      }
    } catch (_) {}
  }

  /// Sinh payload dòng món mới khi tách một phần số lượng sang đơn khác,
  /// bảo toàn nguyên trạng thái chế biến KDS (`ItemStatus`, timestamps, `IsUrged`, `SplitFromItemId`).
  static Map<String, dynamic> buildSplitItemPayload(
    OrderItem item, {
    required int targetOrderId,
    required int moveQty,
  }) {
    return {
      'OrderId': targetOrderId,
      'ItemId': item.itemId,
      'Quantity': moveQty,
      'UnitPrice': item.unitPrice,
      'AddedAt': TimeUtils.toUtcIso(item.addedAt ?? DateTime.now()),
      'IsDeleted': false,
      'Note': item.note,
      'SplitFromItemId': item.orderItemId,
      'ItemStatus': item.effectiveItemStatus,
      if (item.cookingStartedAt != null)
        'CookingStartedAt': TimeUtils.toUtcIso(item.cookingStartedAt!),
      if (item.readyAt != null) 'ReadyAt': TimeUtils.toUtcIso(item.readyAt!),
      if (item.servedAt != null) 'ServedAt': TimeUtils.toUtcIso(item.servedAt!),
      'IsUrged': item.isUrged,
      'IsDamageFee': item.isDamageFee,
    };
  }

  /// Gộp bàn: hỗ trợ gộp thêm bàn trống HOẶC gộp 2+ bàn đang có đơn mở vào đơn chính.
  Future<ApiResult<OrderModel>> mergeTables({
    required int primaryOrderId,
    required int primaryTableId,
    required List<int> secondaryTableIds,
    required int accountId,
  }) async {
    final targets = secondaryTableIds
        .where((id) => id != primaryTableId)
        .toSet()
        .toList();
    if (targets.isEmpty) {
      return ApiResult.failure('Vui lòng chọn ít nhất 1 bàn để gộp.');
    }

    try {
      final primaryRes = await _orderSvc.getOrderById(primaryOrderId);
      if (!primaryRes.isSuccess || primaryRes.data == null) {
        return ApiResult.failure('Không tìm thấy đơn chính.');
      }
      final primaryOrder = primaryRes.data!;
      if (primaryOrder.status != 0) {
        return ApiResult.failure('Đơn chính không ở trạng thái đang mở.');
      }
      if (AiTracker.extractMergedIntoOrderId(primaryOrder.note) != null) {
        return ApiResult.failure('Không thể gộp vào đơn phụ đã gộp trước đó.');
      }

      // Kiểm tra bàn chính và toàn bộ bàn đích hợp lệ (cùng chi nhánh, không Reserved/tạm ẩn)
      final involvedIds = [primaryTableId, ...targets];
      final tblRows = await _db
          .from('DiningTables')
          .select('TableId, BranchId, Status, IsActive')
          .inFilter('TableId', involvedIds);
      final tblMap = <int, Map<String, dynamic>>{
        for (final r in (tblRows as List))
          (r['TableId'] as num).toInt(): Map<String, dynamic>.from(r as Map),
      };
      final primaryTbl = tblMap[primaryTableId];
      if (primaryTbl == null || primaryTbl['IsActive'] == false) {
        return ApiResult.failure('Bàn chính không hợp lệ hoặc đang tạm ẩn.');
      }
      for (final secId in targets) {
        final secTbl = tblMap[secId];
        if (secTbl == null || secTbl['IsActive'] == false) {
          return ApiResult.failure('Bàn gộp #$secId không tồn tại hoặc đang tạm ẩn.');
        }
        if ((secTbl['Status'] as num?)?.toInt() == 2) {
          return ApiResult.failure(
            'Không thể gộp bàn đang ở trạng thái Giữ chỗ (Reserved).',
          );
        }
        if (primaryTbl['BranchId'] != null &&
            secTbl['BranchId'] != null &&
            secTbl['BranchId'] != primaryTbl['BranchId']) {
          return ApiResult.failure('Không thể gộp bàn khác chi nhánh.');
        }
      }

      final mergedIds = <int>{...primaryOrder.mergedTableIds};
      DateTime earliestOpenedAt = primaryOrder.openedAt;
      bool anyUnfinishedItem = false;
      bool mergedBillReq = AiTracker.isPaymentRequested(primaryOrder.note);
      bool allKdsReady = AiTracker.isKitchenReady(primaryOrder.note);
      String? extraCustomerPhone = AiTracker.extractCustomerPhone(primaryOrder.note);
      final List<OrderItem> mutablePrimaryItems = List<OrderItem>.from(
        primaryOrder.items,
      );

      for (final secTableId in targets) {
        final secOrderRes = await _orderSvc.getOpenOrderByTable(secTableId);
        final secOrder = secOrderRes.data;

        if (secOrder != null && secOrder.orderId != primaryOrderId) {
          // Thử RPC merge_orders nếu DB đã chạy migration
          bool mergedViaRpc = false;
          try {
            await _db.rpc(
              'merge_orders',
              params: {
                'p_target_order': primaryOrderId,
                'p_source_order': secOrder.orderId,
                'p_account_id': accountId,
              },
            );
            mergedViaRpc = true;
          } on PostgrestException catch (pe) {
            if (!_isMissingRpcError(pe)) {
              return ApiResult.failure('Lỗi gộp đơn: ${pe.message}');
            }
          }

          if (!mergedViaRpc) {
            // Chuyển các món từ đơn phụ sang đơn chính; không cộng dồn món đã [DONE], [COOKING], hoặc [DAMAGE_FEE]
            for (final secItem in secOrder.items) {
              if (secItem.isDeleted) continue;
              final canMergeQty =
                  !secItem.isDone && !secItem.isCooking && !secItem.isDamageFee;
              OrderItem? match;
              if (canMergeQty) {
                final secCleanNote = AiTracker.cleanDisplayNote(secItem.note);
                for (final pItem in mutablePrimaryItems) {
                  if (!pItem.isDeleted &&
                      !pItem.isDone &&
                      !pItem.isCooking &&
                      !pItem.isDamageFee &&
                      pItem.itemId == secItem.itemId &&
                      AiTracker.cleanDisplayNote(pItem.note) == secCleanNote) {
                    match = pItem;
                    break;
                  }
                }
              }

              if (match != null) {
                final newQty = match.quantity + secItem.quantity;
                await _db
                    .from('OrderItems')
                    .update({'Quantity': newQty})
                    .eq('OrderItemId', match.orderItemId);
                await _db
                    .from('OrderItems')
                    .update({'IsDeleted': true})
                    .eq('OrderItemId', secItem.orderItemId);
                match.quantity = newQty;
              } else {
                await _db
                    .from('OrderItems')
                    .update({'OrderId': primaryOrderId})
                    .eq('OrderItemId', secItem.orderItemId);
                mutablePrimaryItems.add(secItem);
              }
              if (!secItem.isDone) anyUnfinishedItem = true;
            }

            // Đóng đơn nguồn và gắn tag [MERGED_INTO:...] để cancelRate không tính nhầm là hủy đơn
            final closedSourceNote =
                '${secOrder.note ?? ''} [MERGED_INTO:$primaryOrderId]'.trim();
            try {
              await _db
                  .from('Orders')
                  .update({
                    'Status': 2,
                    'ClosedAt': TimeUtils.nowUtcIso(),
                    'Note': closedSourceNote,
                    'MergedIntoOrderId': primaryOrderId,
                  })
                  .eq('OrderId', secOrder.orderId)
                  .eq('Status', 0);
            } on PostgrestException catch (pe) {
              if (pe.code == '42703' || pe.code == 'PGRST204') {
                await _db
                    .from('Orders')
                    .update({
                      'Status': 2,
                      'ClosedAt': TimeUtils.nowUtcIso(),
                      'Note': closedSourceNote,
                    })
                    .eq('OrderId', secOrder.orderId)
                    .eq('Status', 0);
              } else {
                rethrow;
              }
            }
          }

          mergedIds.addAll(secOrder.mergedTableIds);
          if (secOrder.openedAt.isBefore(earliestOpenedAt)) {
            earliestOpenedAt = secOrder.openedAt;
          }
          if (AiTracker.isPaymentRequested(secOrder.note)) mergedBillReq = true;
          if (!AiTracker.isKitchenReady(secOrder.note)) allKdsReady = false;
          extraCustomerPhone ??= AiTracker.extractCustomerPhone(secOrder.note);
        }

        // Khóa bàn phụ sang Occupied (1), ghi nhận OrderTables & đưa vào danh sách bàn gộp
        await _db
            .from('DiningTables')
            .update({'Status': 1})
            .eq('TableId', secTableId);
        try {
          await _db.from('OrderTables').insert({
            'OrderId': primaryOrderId,
            'TableId': secTableId,
            'IsPrimary': false,
          });
        } catch (_) {}
        mergedIds.add(secTableId);
      }

      if (earliestOpenedAt.isBefore(primaryOrder.openedAt)) {
        await _db
            .from('Orders')
            .update({'OpenedAt': TimeUtils.toUtcIso(earliestOpenedAt)})
            .eq('OrderId', primaryOrderId);
      }

      final nextMsCount =
          AiTracker.extractMergeSplitCount(primaryOrder.note) + 1;
      await _orderSvc.patchOrderNote(
        primaryOrderId,
        mergedTableIds: mergedIds.toList(),
        requestPayment: mergedBillReq,
        kitchenReady: anyUnfinishedItem ? false : allKdsReady,
        customerPhone: extraCustomerPhone,
        mergeSplitCount: nextMsCount,
      );

      final isFlaggedOp = nextMsCount >= 3;
      await _logSvc.logAction(
        accountId: accountId,
        actionType: ActionLogType.mergeTables,
        orderId: primaryOrderId,
        isFlagged: isFlaggedOp,
        details: {
          'action': 'MERGE',
          'primaryOrderId': primaryOrderId,
          'primaryTableId': primaryTableId,
          'secondaryTableIds': targets,
          'mergeSplitCount': nextMsCount,
          'summary':
              'Gộp ${targets.length} bàn (${targets.join(',')}) vào đơn #$primaryOrderId',
        },
      );
      if (isFlaggedOp) {
        try {
          await _db.from('Alerts').insert({
            'AccountId': accountId,
            'OrderId': primaryOrderId,
            'AlertType': 1,
            'Severity': 2,
            'Message':
                '[Gộp/Tách bàn bất thường] Đơn #$primaryOrderId đã gộp/tách $nextMsCount lần liên tiếp',
            'AnomalyScore': 0.80,
            'IsResolved': false,
            'CreatedAt': TimeUtils.nowUtcIso(),
          });
        } catch (_) {}
      }

      return await _orderSvc.getOrderById(primaryOrderId);
    } catch (e) {
      return ApiResult.failure('Lỗi gộp bàn: $e');
    }
  }

  /// Tách bill / tách món sang bàn đích (hoặc từ bàn phụ của đơn gộp).
  Future<ApiResult<OrderModel>> splitOrder({
    required int sourceOrderId,
    required int sourceTableId,
    required Map<int, int> splitQtyByOrderItemId,
    required int targetTableId,
    required int accountId,
  }) async {
    if (targetTableId == sourceTableId) {
      return ApiResult.failure('Vui lòng chọn bàn đích khác bàn chính hiện tại.');
    }
    final requestedEntries =
        splitQtyByOrderItemId.entries.where((e) => e.value > 0).toList();
    if (requestedEntries.isEmpty) {
      return ApiResult.failure('Vui lòng chọn ít nhất 1 món để tách.');
    }

    try {
      final srcRes = await _orderSvc.getOrderById(sourceOrderId);
      if (!srcRes.isSuccess || srcRes.data == null) {
        return ApiResult.failure('Không tìm thấy đơn nguồn.');
      }
      final sourceOrder = srcRes.data!;
      if (sourceOrder.status != 0) {
        return ApiResult.failure('Đơn nguồn đã đóng, không thể tách.');
      }

      // Chặn tách sang bàn đích đang giữ chỗ đặt trước (Reserved = 2) hoặc tạm ẩn
      final targetTbl = await _db
          .from('DiningTables')
          .select('TableId, Status, IsActive')
          .eq('TableId', targetTableId)
          .maybeSingle();
      if (targetTbl == null || targetTbl['IsActive'] == false) {
        return ApiResult.failure('Bàn đích không tồn tại hoặc đang tạm ẩn.');
      }
      if ((targetTbl['Status'] as num?)?.toInt() == 2) {
        return ApiResult.failure(
          'Không thể tách đơn sang bàn đang Giữ chỗ đặt trước.',
        );
      }

      // Đảm bảo đơn nguồn còn lại ít nhất 1 phần món sau khi tách
      int remainingQty = 0;
      for (final item in sourceOrder.items) {
        if (item.isDeleted) continue;
        final splitQ = splitQtyByOrderItemId[item.orderItemId] ?? 0;
        final keepQ = item.quantity - splitQ.clamp(0, item.quantity);
        remainingQty += keepQ;
      }
      if (remainingQty <= 0) {
        return ApiResult.failure(
          'Không thể tách toàn bộ món. Hãy dùng tính năng Chuyển bàn nếu muốn dời cả đơn.',
        );
      }

      final itemsJson = requestedEntries
          .map((e) => {'order_item_id': e.key, 'qty': e.value})
          .toList();

      int? targetOrderId;
      try {
        final rpcRes = await _db.rpc(
          'split_order',
          params: {
            'p_source_order': sourceOrderId,
            'p_target_table': targetTableId,
            'p_items': itemsJson,
            'p_account_id': accountId,
          },
        );
        if (rpcRes is Map && rpcRes['targetOrderId'] != null) {
          targetOrderId = (rpcRes['targetOrderId'] as num).toInt();
        }
      } on PostgrestException catch (pe) {
        if (!_isMissingRpcError(pe)) {
          return ApiResult.failure('Lỗi tách đơn: ${pe.message}');
        }
      }

      if (targetOrderId == null) {
        // Fallback trực tiếp trên Supabase REST
        final existingTarget = await _orderSvc.getOpenOrderByTable(targetTableId);
        if (existingTarget.isSuccess && existingTarget.data != null) {
          targetOrderId = existingTarget.data!.orderId;
        } else {
          final created = await _orderSvc.createOrder(
            tableId: targetTableId,
            accountId: accountId,
          );
          if (!created.isSuccess || created.data == null) {
            return ApiResult.failure(
              created.error ?? 'Không thể tạo đơn mới trên bàn đích.',
            );
          }
          targetOrderId = created.data!.orderId;
        }

        for (final item in sourceOrder.items) {
          if (item.isDeleted) continue;
          final rawSplit = splitQtyByOrderItemId[item.orderItemId] ?? 0;
          if (rawSplit <= 0) continue;
          final moveQty = rawSplit.clamp(1, item.quantity);

          if (moveQty >= item.quantity) {
            await _db
                .from('OrderItems')
                .update({'OrderId': targetOrderId})
                .eq('OrderItemId', item.orderItemId);
          } else {
            await _db
                .from('OrderItems')
                .update({'Quantity': item.quantity - moveQty})
                .eq('OrderItemId', item.orderItemId);
            final payload = buildSplitItemPayload(
              item,
              targetOrderId: targetOrderId,
              moveQty: moveQty,
            );
            try {
              await _db.from('OrderItems').insert(payload);
            } on PostgrestException catch (pe) {
              if (pe.code == '42703' || pe.code == 'PGRST204') {
                await _db.from('OrderItems').insert({
                  'OrderId': targetOrderId,
                  'ItemId': item.itemId,
                  'Quantity': moveQty,
                  'UnitPrice': item.unitPrice,
                  'AddedAt': TimeUtils.toUtcIso(item.addedAt ?? DateTime.now()),
                  'IsDeleted': false,
                  'Note': item.note,
                });
              } else {
                rethrow;
              }
            }
          }
        }
        try {
          await _db
              .from('OrderTables')
              .update({'LeftAt': TimeUtils.nowUtcIso()})
              .eq('OrderId', sourceOrderId)
              .eq('TableId', targetTableId);
        } catch (_) {}
      }

      // Gỡ targetTableId khỏi danh sách bàn phụ gộp (nếu bàn đích là 1 bàn đang gộp trong đơn nguồn)
      final updatedMerged = List<int>.from(sourceOrder.mergedTableIds)
        ..remove(targetTableId);
      final nextMsCount =
          AiTracker.extractMergeSplitCount(sourceOrder.note) + 1;
      await _orderSvc.patchOrderNote(
        sourceOrderId,
        mergedTableIds: updatedMerged,
        mergeSplitCount: nextMsCount,
      );

      final isFlaggedOp = nextMsCount >= 3;
      await _logSvc.logAction(
        accountId: accountId,
        actionType: ActionLogType.splitOrder,
        orderId: sourceOrderId,
        isFlagged: isFlaggedOp,
        details: {
          'action': 'SPLIT',
          'sourceOrderId': sourceOrderId,
          'targetOrderId': targetOrderId,
          'targetTableId': targetTableId,
          'itemsCount': requestedEntries.length,
          'mergeSplitCount': nextMsCount,
          'summary':
              'Tách ${requestedEntries.length} dòng món từ đơn #$sourceOrderId sang đơn #$targetOrderId (Bàn #$targetTableId)',
        },
      );
      if (isFlaggedOp) {
        try {
          await _db.from('Alerts').insert({
            'AccountId': accountId,
            'OrderId': sourceOrderId,
            'AlertType': 1,
            'Severity': 2,
            'Message':
                '[Gộp/Tách bàn bất thường] Đơn #$sourceOrderId đã gộp/tách $nextMsCount lần liên tiếp',
            'AnomalyScore': 0.80,
            'IsResolved': false,
            'CreatedAt': TimeUtils.nowUtcIso(),
          });
        } catch (_) {}
      }

      return await _orderSvc.getOrderById(targetOrderId);
    } catch (e) {
      return ApiResult.failure('Lỗi tách bàn/tách bill: $e');
    }
  }

  /// Tách 1 bàn phụ ra khỏi nhóm bàn gộp và giải phóng bàn đó về trạng thái Trống.
  Future<ApiResult<OrderModel>> unmergeTable({
    required int primaryOrderId,
    required int secondaryTableId,
    required int accountId,
  }) async {
    try {
      final primaryRes = await _orderSvc.getOrderById(primaryOrderId);
      if (!primaryRes.isSuccess || primaryRes.data == null) {
        return ApiResult.failure('Không tìm thấy đơn chính.');
      }
      final order = primaryRes.data!;
      final updatedMerged = List<int>.from(order.mergedTableIds)
        ..remove(secondaryTableId);

      await _orderSvc.patchOrderNote(
        primaryOrderId,
        mergedTableIds: updatedMerged,
      );

      final openOnSec = await _db
          .from('Orders')
          .select('OrderId')
          .eq('TableId', secondaryTableId)
          .eq('Status', 0)
          .limit(1);
      if ((openOnSec as List).isEmpty) {
        await _db
            .from('DiningTables')
            .update({'Status': 0})
            .eq('TableId', secondaryTableId);
      }

      await _logSvc.logAction(
        accountId: accountId,
        actionType: ActionLogType.unmergeTable,
        orderId: primaryOrderId,
        details: {
          'action': 'UNMERGE',
          'primaryOrderId': primaryOrderId,
          'secondaryTableId': secondaryTableId,
          'summary':
              'Tách bàn phụ #$secondaryTableId khỏi đơn gộp #$primaryOrderId',
        },
      );

      return await _orderSvc.getOrderById(primaryOrderId);
    } catch (e) {
      return ApiResult.failure('Lỗi tách bàn phụ: $e');
    }
  }
}
