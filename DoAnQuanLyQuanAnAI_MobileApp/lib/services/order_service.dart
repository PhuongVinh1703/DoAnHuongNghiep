import 'package:doanquanlyquananai_mobileapp/core/network/api_response.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/time_utils.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order_item.dart';
import 'package:doanquanlyquananai_mobileapp/services/action_log_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class OrderService {
  final _db = Supabase.instance.client;
  static final Set<int> _creatingTableIds = <int>{};

  /// Chọn đơn mở gần nhất có món trước các đơn nháp rỗng và giữ món cũ
  /// khi cột IsDeleted chưa được khai tạo (NULL được xem là chưa xóa).
  static Map<String, dynamic>? selectOpenOrderPayload(
    List<Map<String, dynamic>> orders,
  ) {
    if (orders.isEmpty) return null;

    final normalizedOrders = orders.map((order) {
      final items = (order['OrderItems'] as List? ?? [])
          .where((item) => item is Map && item['IsDeleted'] != true)
          .toList();
      return <String, dynamic>{...order, 'OrderItems': items};
    }).toList();

    return normalizedOrders.firstWhere(
      (order) => (order['OrderItems'] as List).isNotEmpty,
      orElse: () => normalizedOrders.first,
    );
  }

  /// Lấy đơn mở của bàn; các đơn mới nhất có món được ưu tiên hơn đơn nháp rỗng.
  Future<ApiResult<OrderModel?>> getOpenOrderByTable(int tableId) async {
    try {
      final res = await _db
          .from('Orders')
          .select(
            '*, OrderItems(*, MenuItems(*)), DiningTables(TableName, BranchId), Accounts(FullName)',
          )
          .eq('TableId', tableId)
          .eq('Status', 0)
          .order('OpenedAt', ascending: false);

      final rows = (res as List).cast<Map<String, dynamic>>();
      final selected = selectOpenOrderPayload(rows);
      if (selected == null) return ApiResult.success(null);

      return ApiResult.success(OrderModel.fromJson(selected));
    } catch (e) {
      return ApiResult.failure('Lỗi lấy đơn hàng mở của bàn: $e');
    }
  }

  Future<ApiResult<OrderModel>> getOrderById(int orderId) async {
    try {
      final res = await _db
          .from('Orders')
          .select(
            '*, OrderItems(*, MenuItems(*)), DiningTables(TableName, BranchId), Accounts(FullName)',
          )
          .eq('OrderId', orderId)
          .single();

      // Lọc items chưa xóa; NULL biểu thị bản ghi chưa bị xóa.
      final items = (res['OrderItems'] as List? ?? [])
          .where((i) => i is Map && i['IsDeleted'] != true)
          .toList();
      res['OrderItems'] = items;

      return ApiResult.success(OrderModel.fromJson(res));
    } catch (e) {
      return ApiResult.failure('Không tìm thấy đơn hàng: $e');
    }
  }

  Future<ApiResult<List<OrderModel>>> getOrders({
    int? status,
    int? branchId,
    int page = 1,
    int pageSize = 50,
  }) async {
    try {
      final selectCols = branchId != null
          ? '*, OrderItems(*, MenuItems(*)), DiningTables!inner(TableName, BranchId), Accounts(FullName)'
          : '*, OrderItems(*, MenuItems(*)), DiningTables(TableName, BranchId), Accounts(FullName)';

      var query = _db.from('Orders').select(selectCols);

      if (status != null) {
        query = query.eq('Status', status);
      }
      if (branchId != null) {
        // Lọc trực tiếp theo chi nhánh trên DB trước khi phân trang .range()
        query = query.eq('DiningTables.BranchId', branchId);
      }

      final from = (page - 1) * pageSize;
      final to = from + pageSize - 1;
      final res = await query
          .order('OpenedAt', ascending: false)
          .range(from, to);

      final list = (res as List).map((e) {
        // Lọc các items hoạt động; NULL biểu thị bản ghi chưa bị xóa.
        final items = (e['OrderItems'] as List? ?? [])
            .where((i) => i is Map && i['IsDeleted'] != true)
            .toList();
        e['OrderItems'] = items;
        return OrderModel.fromJson(e);
      }).toList();

      return ApiResult.success(list);
    } catch (e) {
      return ApiResult.failure('Lỗi tải danh sách đơn hàng: $e');
    }
  }

  /// Lấy đơn mở gắn trực tiếp với tableId hoặc đơn gộp có chứa tableId trong [MERGED_TABLES:...].
  Future<ApiResult<OrderModel?>> getOpenOrderCoveringTable(int tableId) async {
    final direct = await getOpenOrderByTable(tableId);
    if (!direct.isSuccess || direct.data != null) return direct;

    try {
      final res = await _db
          .from('Orders')
          .select(
            '*, OrderItems(*, MenuItems(*)), DiningTables(TableName, BranchId), Accounts(FullName)',
          )
          .eq('Status', 0)
          .ilike('Note', '%[MERGED_TABLES:%')
          .order('OpenedAt', ascending: false);

      final rows = (res as List).cast<Map<String, dynamic>>();
      for (final r in rows) {
        final note = r['Note']?.toString();
        if (AiTracker.extractMergedTableIds(note).contains(tableId)) {
          final selected = selectOpenOrderPayload([r]);
          if (selected != null) {
            return ApiResult.success(OrderModel.fromJson(selected));
          }
        }
      }
      return ApiResult.success(null);
    } catch (e) {
      return ApiResult.failure('Lỗi lấy đơn hàng bàn gộp: $e');
    }
  }

  /// Lấy toàn bộ TableId đang có đơn mở (Status = 0) gồm cả bàn phụ đã gộp, phân trang đầy đủ.
  Future<ApiResult<Set<int>>> getAllOpenOrderTableIds({int? branchId}) async {
    try {
      final tableIds = <int>{};
      const batchSize = 1000;
      int offset = 0;

      while (true) {
        final selectCols = branchId != null
            ? 'OrderId, TableId, Note, DiningTables!inner(BranchId)'
            : 'OrderId, TableId, Note';
        var query = _db.from('Orders').select(selectCols).eq('Status', 0);
        if (branchId != null) {
          query = query.eq('DiningTables.BranchId', branchId);
        }
        final batch = await query
            .order('OrderId', ascending: true)
            .range(offset, offset + batchSize - 1);
        for (final row in (batch as List)) {
          final tid = (row['TableId'] as num?)?.toInt();
          if (tid != null) tableIds.add(tid);
          final note = row['Note']?.toString();
          tableIds.addAll(AiTracker.extractMergedTableIds(note));
        }
        if (batch.length < batchSize) break;
        offset += batchSize;
      }

      return ApiResult.success(tableIds);
    } catch (e) {
      return ApiResult.failure('Lỗi lấy danh sách bàn đang mở đơn: $e');
    }
  }

  Future<ApiResult<OrderModel>> createOrder({
    required int tableId,
    required int accountId,
    String? note,
  }) async {
    if (_creatingTableIds.contains(tableId)) {
      return ApiResult.failure('Bàn này đang được mở đơn, vui lòng đợi.');
    }
    _creatingTableIds.add(tableId);
    try {
      // 1. Kiểm tra nếu bàn đã có đơn mở (Status = 0) thì dùng lại thay vì tạo trùng
      final existingOpen = await getOpenOrderByTable(tableId);
      if (existingOpen.isSuccess && existingOpen.data != null) {
        final existingOrder = existingOpen.data!;
        final incomingPhone = AiTracker.extractCustomerPhone(note);
        if (incomingPhone != null && incomingPhone.isNotEmpty) {
          final patched = await patchOrderNote(
            existingOrder.orderId,
            customerPhone: incomingPhone,
          );
          if (patched.isSuccess && patched.data != null) {
            return patched;
          }
        }
        return ApiResult.success(existingOrder);
      }

      // 2. Tạo order mới
      final res = await _db
          .from('Orders')
          .insert({
            'TableId': tableId,
            'AccountId': accountId,
            'Status': 0, // Open
            'OpenedAt': TimeUtils.nowUtcIso(),
            'Note': note ?? '',
          })
          .select('OrderId')
          .single();

      final newOrderId = res['OrderId'] as int;

      // 3. Hậu kiểm race condition đa thiết bị: nếu một máy khác vừa tạo đơn mở trước đó vài ms,
      // giữ đơn sớm nhất (hoặc đơn đã có món) và hủy bản nháp dư thừa.
      final openRows = await _db
          .from('Orders')
          .select('OrderId, OrderItems(OrderItemId, IsDeleted)')
          .eq('TableId', tableId)
          .eq('Status', 0)
          .order('OrderId', ascending: true);
      final openList = (openRows as List).cast<Map<String, dynamic>>();
      if (openList.length > 1) {
        final withItems = openList.where((o) {
          final items = (o['OrderItems'] as List? ?? [])
              .where((i) => i is Map && i['IsDeleted'] != true);
          return items.isNotEmpty;
        }).toList();
        final winnerId = withItems.isNotEmpty
            ? (withItems.first['OrderId'] as int)
            : (openList.first['OrderId'] as int);
        if (winnerId != newOrderId) {
          await _db
              .from('Orders')
              .update({
                'Status': 2,
                'ClosedAt': TimeUtils.nowUtcIso(),
              })
              .eq('OrderId', newOrderId)
              .eq('Status', 0);
          return await getOrderById(winnerId);
        }
      }

      // 4. Đồng bộ cập nhật trạng thái bàn thành Occupied (1)
      await _db
          .from('DiningTables')
          .update({'Status': 1})
          .eq('TableId', tableId);

      // 5. Trả về order đầy đủ thông tin
      return await getOrderById(newOrderId);
    } catch (e) {
      return ApiResult.failure('Lỗi tạo đơn hàng: $e');
    } finally {
      _creatingTableIds.remove(tableId);
    }
  }

  /// Thêm món — chỉ cộng dồn nếu món đó chưa được Bếp nấu xong ([DONE]) và có cùng ghi chú
  Future<ApiResult<OrderModel>> addItem(
    int orderId,
    int itemId,
    int qty, {
    String? note,
  }) async {
    if (qty <= 0) {
      return ApiResult.failure('Số lượng món thêm phải lớn hơn 0.');
    }
    try {
      // Đảm bảo đơn vẫn đang mở (Status = 0) trước khi thêm món
      final orderCheck = await _db
          .from('Orders')
          .select('Status')
          .eq('OrderId', orderId)
          .maybeSingle();
      if (orderCheck == null || orderCheck['Status'] != 0) {
        return ApiResult.failure(
          'Đơn hàng đã đóng hoặc đã thanh toán, không thể thêm món.',
        );
      }

      // 1. Lấy danh sách các dòng của món này trong OrderItems;
      // lọc IsDeleted != true ở Dart để xử lý đồng nhất cả bản ghi có IsDeleted IS NULL.
      final existingRows = await _db
          .from('OrderItems')
          .select()
          .eq('OrderId', orderId)
          .eq('ItemId', itemId);

      final rows = (existingRows as List? ?? [])
          .where((r) => r is Map && r['IsDeleted'] != true)
          .toList();
      final cleanNewNote = AiTracker.cleanDisplayNote(note);

      // Tìm dòng chưa lên món ([DONE]) và có cùng ghi chú để cộng dồn
      Map<String, dynamic>? matchingRow;
      for (final r in rows) {
        final rNote = r['Note']?.toString();
        if (!AiTracker.isItemDone(rNote) &&
            AiTracker.cleanDisplayNote(rNote) == cleanNewNote) {
          matchingRow = r as Map<String, dynamic>;
          break;
        }
      }

      if (matchingRow != null) {
        final newQty = (matchingRow['Quantity'] as int) + qty;
        await _db
            .from('OrderItems')
            .update({'Quantity': newQty})
            .eq('OrderItemId', matchingRow['OrderItemId']);
      } else {
        // Món chưa có hoặc đợt trước Bếp đã nấu xong -> Tạo dòng mới để Bếp nhận thông báo nấu tiếp
        final menuItem = await _db
            .from('MenuItems')
            .select('Price, IsAvailable')
            .eq('ItemId', itemId)
            .single();
        if (menuItem['IsAvailable'] == false) {
          return ApiResult.failure('Món ăn hiện đã tạm hết.');
        }
        final double price = (menuItem['Price'] as num).toDouble();

        await _db.from('OrderItems').insert({
          'OrderId': orderId,
          'ItemId': itemId,
          'Quantity': qty,
          'UnitPrice': price,
          'AddedAt': TimeUtils.nowUtcIso(),
          'IsDeleted': false,
          'Note': cleanNewNote.isNotEmpty ? cleanNewNote : null,
        });
      }

      // Nếu đơn trước đó đã đánh dấu [KDS_READY], khi gọi thêm món mới thì gỡ [KDS_READY] trên bản Note mới nhất
      await patchOrderNote(orderId, kitchenReadyOnlyIfCurrentlyTrue: true);

      return await getOrderById(orderId);
    } catch (e) {
      return ApiResult.failure('Lỗi thêm món: $e');
    }
  }

  /// Cập nhật số lượng — số lượng <= 0 sẽ xóa mềm (IsDeleted = true)
  Future<ApiResult<OrderModel>> updateItemQty(
    int orderId,
    int orderItemId,
    int qty,
  ) async {
    try {
      final orderCheck = await _db
          .from('Orders')
          .select('Status')
          .eq('OrderId', orderId)
          .maybeSingle();
      if (orderCheck == null || orderCheck['Status'] != 0) {
        return ApiResult.failure(
          'Đơn hàng đã thanh toán hoặc đã hủy, không thể sửa món.',
        );
      }

      if (qty <= 0) {
        await _db
            .from('OrderItems')
            .update({'IsDeleted': true})
            .eq('OrderItemId', orderItemId);
      } else {
        await _db
            .from('OrderItems')
            .update({'Quantity': qty})
            .eq('OrderItemId', orderItemId);
      }
      return await getOrderById(orderId);
    } catch (e) {
      return ApiResult.failure('Lỗi cập nhật số lượng món: $e');
    }
  }

  Future<ApiResult<OrderModel>> removeItem(int orderId, int orderItemId) async {
    try {
      final orderCheck = await _db
          .from('Orders')
          .select('Status')
          .eq('OrderId', orderId)
          .maybeSingle();
      if (orderCheck == null || orderCheck['Status'] != 0) {
        return ApiResult.failure(
          'Đơn hàng đã thanh toán hoặc đã hủy, không thể xóa món.',
        );
      }

      await _db
          .from('OrderItems')
          .update({'IsDeleted': true})
          .eq('OrderItemId', orderItemId);

      // Nếu xóa dòng phụ thu đền bù hư hại ([DAMAGE_FEE]) trước thanh toán -> ghi cảnh báo AI ngay
      try {
        final itemRow = await _db
            .from('OrderItems')
            .select('Note, UnitPrice, Quantity')
            .eq('OrderItemId', orderItemId)
            .maybeSingle();
        if (itemRow != null &&
            AiTracker.isDamageFeeItem(itemRow['Note']?.toString())) {
          final orderRow = await _db
              .from('Orders')
              .select('AccountId')
              .eq('OrderId', orderId)
              .maybeSingle();
          await _db.from('Alerts').insert({
            'AccountId': orderRow?['AccountId'],
            'OrderId': orderId,
            'AlertType': 0,
            'Severity': 2,
            'Message':
                '[Xóa phụ thu hư hại] Đã xóa khoản đền bù tài sản trước khi thanh toán đơn #$orderId',
            'AnomalyScore': 0.94,
            'IsResolved': false,
            'CreatedAt': DateTime.now().toUtc().toIso8601String(),
          });
        }
      } catch (_) {}

      return await getOrderById(orderId);
    } catch (e) {
      return ApiResult.failure('Lỗi xóa món: $e');
    }
  }

  /// Cập nhật ghi chú từng món ăn (chứa tag [DONE] khi bếp làm xong món)
  Future<ApiResult<void>> updateOrderItemNote(
    int orderItemId,
    String? note,
  ) async {
    try {
      await _db
          .from('OrderItems')
          .update({'Note': note})
          .eq('OrderItemId', orderItemId);
      return ApiResult.success(null);
    } catch (e) {
      return ApiResult.failure('Lỗi cập nhật trạng thái món: $e');
    }
  }

  /// Cập nhật trạng thái bếp chuẩn hóa cho từng món (`ItemStatus`: 0=Pending, 1=Cooking, 2=Ready, 3=Served),
  /// đồng thời dual-write timestamp (`CookingStartedAt`/`ReadyAt`/`ServedAt`) và fallback Note nếu DB chưa migrate.
  Future<ApiResult<void>> updateOrderItemStatus({
    required int orderItemId,
    required int itemStatus,
    String? updatedNote,
    bool? isUrged,
    bool updateStatusTimestamp = true,
  }) async {
    final nowIso = TimeUtils.nowUtcIso();
    final payload = <String, dynamic>{
      'ItemStatus': itemStatus,
      if (updateStatusTimestamp && itemStatus == 1) 'CookingStartedAt': nowIso,
      if (updateStatusTimestamp && itemStatus == 2) 'ReadyAt': nowIso,
      if (updateStatusTimestamp && itemStatus == 3) 'ServedAt': nowIso,
      'Note': ?updatedNote,
      if (isUrged != null || itemStatus >= 2) 'IsUrged': isUrged ?? false,
    };

    try {
      try {
        await _db
            .from('OrderItems')
            .update(payload)
            .eq('OrderItemId', orderItemId);
      } on PostgrestException catch (pe) {
        if (pe.code == '42703' || pe.code == 'PGRST204') {
          if (updatedNote != null) {
            await _db
                .from('OrderItems')
                .update({'Note': updatedNote})
                .eq('OrderItemId', orderItemId);
          }
        } else {
          rethrow;
        }
      }
      return ApiResult.success(null);
    } catch (e) {
      return ApiResult.failure('Lỗi cập nhật trạng thái chế biến món: $e');
    }
  }

  /// Bếp báo hết món / nguyên liệu: hủy mềm duy nhất OrderItem với tag `[KDS_OOS]`,
  /// không chạm `Orders.Note` (không làm tăng `voidCount`/`rac` của Phục vụ),
  /// cập nhật lại Subtotal đơn và tùy chọn tạm ẩn món khỏi thực đơn.
  Future<ApiResult<void>> cancelItemByKitchen({
    required int orderId,
    required OrderItem item,
    required int accountId,
    required String reason,
    bool markMenuUnavailable = false,
  }) async {
    try {
      final orderCheck = await _db
          .from('Orders')
          .select('Status')
          .eq('OrderId', orderId)
          .maybeSingle();
      if (orderCheck == null || orderCheck['Status'] != 0) {
        return ApiResult.failure('Đơn hàng đã đóng, không thể hủy món từ KDS.');
      }

      final cleanReason = reason.trim().isEmpty
          ? 'Hết nguyên liệu'
          : reason.trim();
      final existingClean = AiTracker.cleanDisplayNote(item.note);
      final noteParts = <String>[
        if (existingClean.isNotEmpty) existingClean,
        'Hết món: $cleanReason',
        AiTracker.itemKdsOutOfStockTag,
      ];
      final updatedNote = noteParts.join(' ').trim();

      await _db
          .from('OrderItems')
          .update({'IsDeleted': true, 'Note': updatedNote})
          .eq('OrderItemId', item.orderItemId);

      // Tính lại Subtotal từ các món còn hiệu lực
      final remaining = await _db
          .from('OrderItems')
          .select('Quantity, UnitPrice')
          .eq('OrderId', orderId)
          .neq('IsDeleted', true);
      double newSubtotal = 0;
      for (final row in (remaining as List)) {
        final qty = (row['Quantity'] as num?)?.toInt() ?? 0;
        final price = (row['UnitPrice'] as num? ?? 0).toDouble();
        newSubtotal += qty * price;
      }
      await _db
          .from('Orders')
          .update({'Subtotal': newSubtotal})
          .eq('OrderId', orderId);

      if (markMenuUnavailable && item.itemId > 0) {
        try {
          await _db
              .from('MenuItems')
              .update({'IsAvailable': false})
              .eq('ItemId', item.itemId);
        } catch (_) {}
      }

      await ActionLogService().logAction(
        accountId: accountId,
        actionType: ActionLogType.kitchenOutOfStock,
        orderId: orderId,
        isFlagged: false,
        details: {
          'orderItemId': item.orderItemId,
          'itemId': item.itemId,
          'itemName': item.itemName,
          'reason': cleanReason,
          'markMenuUnavailable': markMenuUnavailable,
          'summary': 'Bếp báo hết món "${item.itemName}": $cleanReason',
        },
      );

      return ApiResult.success(null);
    } catch (e) {
      return ApiResult.failure('Lỗi báo hết món từ Bếp: $e');
    }
  }

  /// Đọc Note mới nhất từ DB rồi chỉ cập nhật tag cần thiết để tránh ghi đè chéo giữa KDS và Phục vụ.
  Future<ApiResult<OrderModel>> patchOrderNote(
    int orderId, {
    bool? requestPayment,
    bool? kitchenReady,
    bool kitchenReadyOnlyIfCurrentlyTrue = false,
    String? customerPhone,
    AiTracker? tracker,
    List<int>? mergedTableIds,
    double? slaCompPercent,
    int? mergeSplitCount,
  }) async {
    try {
      final row = await _db
          .from('Orders')
          .select('Note, OpenedAt')
          .eq('OrderId', orderId)
          .maybeSingle();
      if (row == null) {
        return ApiResult.failure('Không tìm thấy đơn hàng để cập nhật ghi chú.');
      }

      final latestNote = row['Note']?.toString();
      if (kitchenReadyOnlyIfCurrentlyTrue &&
          !AiTracker.isKitchenReady(latestNote)) {
        return await getOrderById(orderId);
      }

      final openedAt = TimeUtils.tryParseServerToLocal(row['OpenedAt']);
      final mergedTracker = tracker != null
          ? AiTracker.mergeFromOrderNote(
              latestNote,
              tracker,
              openedAt: openedAt,
            )
          : null;

      final nextNote = AiTracker.buildUpdatedNote(
        currentNote: latestNote,
        requestPayment: requestPayment,
        kitchenReady: kitchenReadyOnlyIfCurrentlyTrue ? false : kitchenReady,
        customerPhone: customerPhone,
        tracker: mergedTracker,
        mergedTableIds: mergedTableIds,
        slaCompPercent: slaCompPercent,
        mergeSplitCount: mergeSplitCount,
      );

      final structuredPayload = <String, dynamic>{
        'Note': nextNote,
        'IsKitchenReady': AiTracker.isKitchenReady(nextNote),
        'IsPaymentRequested': AiTracker.isPaymentRequested(nextNote),
        'SlaCompPercent': AiTracker.extractSlaCompPercent(nextNote),
        'CustomerPhone': AiTracker.extractCustomerPhone(nextNote),
        'MergeSplitCount': AiTracker.extractMergeSplitCount(nextNote),
      };
      try {
        await _db
            .from('Orders')
            .update(structuredPayload)
            .eq('OrderId', orderId);
      } on PostgrestException catch (pe) {
        if (pe.code == '42703' || pe.code == 'PGRST204') {
          await _db
              .from('Orders')
              .update({'Note': nextNote})
              .eq('OrderId', orderId);
        } else {
          rethrow;
        }
      }
      return await getOrderById(orderId);
    } catch (e) {
      return ApiResult.failure('Lỗi đồng bộ ghi chú đơn hàng: $e');
    }
  }

  /// Cập nhật ghi chú đơn hàng (chứa các tag AI, BILL_REQ, KDS_READY)
  Future<ApiResult<OrderModel>> updateOrderNote(
    int orderId,
    String note,
  ) async {
    try {
      await _db.from('Orders').update({'Note': note}).eq('OrderId', orderId);

      return await getOrderById(orderId);
    } catch (e) {
      return ApiResult.failure('Lỗi cập nhật ghi chú đơn hàng: $e');
    }
  }

  Future<ApiResult<void>> cancelOrder(int orderId) async {
    try {
      // 1. Lấy TableId và kiểm tra Status trước khi hủy
      final order = await _db
          .from('Orders')
          .select('TableId, Status')
          .eq('OrderId', orderId)
          .maybeSingle();
      if (order == null) {
        return ApiResult.failure('Không tìm thấy đơn hàng.');
      }
      if (order['Status'] != 0) {
        return ApiResult.failure(
          'Đơn hàng đã thanh toán hoặc đã hủy trước đó, không thể hủy lại.',
        );
      }
      final tableId = order['TableId'] as int;

      // 2. Cập nhật nguyên tử chỉ khi Status = 0 để tuyệt đối không ghi đè đơn đã thanh toán (Status = 1)
      final cancelledRows = await _db
          .from('Orders')
          .update({'Status': 2, 'ClosedAt': TimeUtils.nowUtcIso()})
          .eq('OrderId', orderId)
          .eq('Status', 0)
          .select('OrderId');

      if ((cancelledRows as List).isEmpty) {
        return ApiResult.failure(
          'Đơn hàng vừa được thanh toán hoặc đóng ở thiết bị khác, không thể hủy.',
        );
      }

      // 3. Chỉ giải phóng bàn (Status = 0) nếu bàn không còn đơn mở nào khác
      final remainingOpen = await _db
          .from('Orders')
          .select('OrderId')
          .eq('TableId', tableId)
          .eq('Status', 0)
          .limit(1);
      if ((remainingOpen as List).isEmpty) {
        await _db
            .from('DiningTables')
            .update({'Status': 0})
            .eq('TableId', tableId);
      }

      return ApiResult.success(null);
    } catch (e) {
      return ApiResult.failure('Lỗi hủy đơn hàng: $e');
    }
  }
}
