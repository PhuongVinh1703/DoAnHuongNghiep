import 'dart:async';
import 'package:flutter/material.dart';
import 'package:doanquanlyquananai_mobileapp/models/table/dining_table.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order_item.dart';
import 'package:doanquanlyquananai_mobileapp/models/reservation/reservation.dart';
import 'package:doanquanlyquananai_mobileapp/services/table_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/order_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/reservation_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/slow_dish_service.dart';
import 'package:doanquanlyquananai_mobileapp/core/network/realtime_resync_helper.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/error_handler.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/time_utils.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class TableLiveSummary {
  final int orderId;
  final DateTime openedAt;
  final double subtotal;
  final int totalItems;
  final int doneItems;
  final int overdueItems;
  final bool isBillRequested;
  final bool isKitchenReady;

  const TableLiveSummary({
    required this.orderId,
    required this.openedAt,
    required this.subtotal,
    required this.totalItems,
    required this.doneItems,
    required this.overdueItems,
    required this.isBillRequested,
    required this.isKitchenReady,
  });
}

class TableProvider extends ChangeNotifier {
  List<DiningTable> _tables = [];
  Map<int, Reservation> _reservationsByTable = {};
  Map<int, int> _secondaryToPrimaryTableId = {};
  Map<int, List<String>> _mergedTableNamesByPrimary = {};
  Map<int, TableLiveSummary> _liveSummariesByTable = {};
  bool _isLoading = false;
  String? _errorMessage;

  TableProvider();

  List<DiningTable> get tables => _tables;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;

  /// Lấy thông tin phiếu đặt bàn gần nhất của một bàn (nếu có)
  Reservation? getReservationForTable(int tableId) => _reservationsByTable[tableId];

  /// Nếu `tableId` là bàn phụ đang được gộp vào đơn khác, trả về ID bàn chính
  int? getPrimaryTableIdFor(int tableId) => _secondaryToPrimaryTableId[tableId];

  /// Danh sách tên các bàn phụ đang gộp vào bàn chính `tableId`
  List<String> getMergedTableNames(int tableId) =>
      _mergedTableNamesByPrimary[tableId] ?? const [];

  /// Lấy thông tin live (tổng tiền, tiến độ bếp, thời gian mở, báo bill) của bàn đang có khách
  TableLiveSummary? getLiveSummaryForTable(int tableId) =>
      _liveSummariesByTable[tableId];

  int? _currentBranchId;
  RealtimeChannel? _realtimeChannel;
  RealtimeResyncHelper? _resyncHelper;
  Timer? _realtimeDebounce;
  bool _pendingReload = false;

  void _scheduleRealtimeLoad() {
    _realtimeDebounce?.cancel();
    _realtimeDebounce = Timer(const Duration(milliseconds: 350), () {
      loadTables(branchId: _currentBranchId, showLoading: false);
    });
  }

  void _subscribeRealtime() {
    if (_realtimeChannel != null) return;
    _resyncHelper ??= RealtimeResyncHelper(
      onResync: () => loadTables(branchId: _currentBranchId, showLoading: false),
    )..start();
    _realtimeChannel = Supabase.instance.client
        .channel('diningtables-reservations-realtime')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'DiningTables',
          callback: (_) => _scheduleRealtimeLoad(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'Reservations',
          callback: (_) => _scheduleRealtimeLoad(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'Orders',
          callback: (_) => _scheduleRealtimeLoad(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'OrderItems',
          callback: (_) => _scheduleRealtimeLoad(),
        );
    _realtimeChannel!.subscribe(
      (status, _) => _resyncHelper?.onChannelSubscribeStatus(status),
    );
  }

  @override
  void dispose() {
    _realtimeDebounce?.cancel();
    _resyncHelper?.dispose();
    _resyncHelper = null;
    if (_realtimeChannel != null) {
      Supabase.instance.client.removeChannel(_realtimeChannel!);
    }
    super.dispose();
  }

  /// Xóa dữ liệu cache khi đăng xuất
  void clear() {
    _realtimeDebounce?.cancel();
    _realtimeDebounce = null;
    _resyncHelper?.dispose();
    _resyncHelper = null;
    if (_realtimeChannel != null) {
      Supabase.instance.client.removeChannel(_realtimeChannel!);
      _realtimeChannel = null;
    }
    _tables = [];
    _reservationsByTable = {};
    _secondaryToPrimaryTableId = {};
    _mergedTableNamesByPrimary = {};
    _liveSummariesByTable = {};
    _isLoading = false;
    _pendingReload = false;
    _errorMessage = null;
    _currentBranchId = null;
    notifyListeners();
  }

  Future<void> loadTables({int? branchId, bool showLoading = true}) async {
    _currentBranchId = branchId;
    _subscribeRealtime();

    if (_isLoading) {
      _pendingReload = true;
      return;
    }

    _isLoading = true;
    if (showLoading) {
      _errorMessage = null;
      notifyListeners();
    }

    try {
      final tableService = TableService();
      final tableResult = await tableService.getTables(branchId: branchId);

      if (tableResult.isSuccess && tableResult.data != null) {
        List<DiningTable> fetchedTables = tableResult.data!;
        final Map<int, Reservation> nextResMap = {};
        final Set<int> activeWindowReservedTableIds = {};
        final Set<int> farFutureReservedTableIds = {};

        // 1. Đối chiếu danh sách Đặt bàn đã xác nhận (Status = 1) theo khung giờ thông minh
        try {
          final resResult = await ReservationService().getReservations(
            status: 1,
            branchId: branchId,
            pageSize: 500,
          );
          if (resResult.isSuccess && resResult.data != null) {
            final now = DateTime.now();
            for (final r in resResult.data!) {
              if (r.isSeated) continue;
              final tId = r.assignedTableId;
              if (tId == null) continue;

              final diffMins = r.reservedAt.difference(now).inMinutes;
              // Lưu thông tin đặt bàn nếu nằm trong khoảng [-90 phút (quá giờ), +180 phút (sắp đến)]
              if (diffMins >= -90 && diffMins <= 180) {
                final existing = nextResMap[tId];
                if (existing == null ||
                    r.reservedAt.difference(now).inMinutes.abs() <
                        existing.reservedAt.difference(now).inMinutes.abs()) {
                  nextResMap[tId] = r;
                }
              }

              // Chỉ khóa bàn sang màu Vàng (Status = 2) khi còn cách giờ hẹn <= 60 phút (và chưa quá hẹn 45 phút)
              if (diffMins <= 60 && diffMins >= -45) {
                activeWindowReservedTableIds.add(tId);
              } else if (diffMins > 60) {
                farFutureReservedTableIds.add(tId);
              }
            }
          }
        } catch (_) {}

        // 2. Đối chiếu trạng thái bàn với TOÀN BỘ Order đang mở của chi nhánh (không bị cắt ở mốc 50 đơn)
        try {
          final orderService = OrderService();
          final openTableIdsRes = await orderService.getAllOpenOrderTableIds(
            branchId: branchId,
          );

          if (openTableIdsRes.isSuccess && openTableIdsRes.data != null) {
            final Set<int> occupiedTableIds = openTableIdsRes.data!;

            for (int i = 0; i < fetchedTables.length; i++) {
              final table = fetchedTables[i];
              if (occupiedTableIds.contains(table.tableId)) {
                if (table.status != 1) {
                  fetchedTables[i] = DiningTable(
                    tableId: table.tableId,
                    tableName: table.tableName,
                    capacity: table.capacity,
                    status: 1,
                    isActive: table.isActive,
                    branchId: table.branchId,
                  );
                  () async {
                    try {
                      await tableService.updateStatus(table.tableId, 1);
                    } catch (_) {}
                  }();
                }
              } else if (activeWindowReservedTableIds.contains(table.tableId)) {
                // Tự động chuyển bàn sang Đã đặt (Status = 2) khi vào khung giờ 60 phút trước giờ hẹn
                if (table.status != 2) {
                  fetchedTables[i] = DiningTable(
                    tableId: table.tableId,
                    tableName: table.tableName,
                    capacity: table.capacity,
                    status: 2,
                    isActive: table.isActive,
                    branchId: table.branchId,
                  );
                  () async {
                    try {
                      await tableService.updateStatus(table.tableId, 2);
                    } catch (_) {}
                  }();
                }
              } else {
                // Nếu bàn đang bị treo Occupied (1) không có order, hoặc bị khóa sớm cho lịch đặt còn xa (> 60p)
                final shouldReleaseEarlyLock =
                    table.status == 2 && farFutureReservedTableIds.contains(table.tableId);
                if (table.status == 1 || shouldReleaseEarlyLock) {
                  fetchedTables[i] = DiningTable(
                    tableId: table.tableId,
                    tableName: table.tableName,
                    capacity: table.capacity,
                    status: 0,
                    isActive: table.isActive,
                    branchId: table.branchId,
                  );
                  () async {
                    try {
                      await tableService.updateStatus(table.tableId, 0);
                    } catch (_) {}
                  }();
                }
              }
            }
          }
        } catch (_) {}

        _reservationsByTable = nextResMap;
        _tables = fetchedTables;

        // 3. Ánh xạ thông tin nhóm bàn gộp & thống kê live (tổng tiền, tiến độ bếp, món trễ, báo bill)
        final nextSecToPrimary = <int, int>{};
        final nextMergedNames = <int, List<String>>{};
        final nextSummaries = <int, TableLiveSummary>{};
        try {
          Future<List<dynamic>> runLiveQuery(bool withStructuredCols) async {
            final cols = withStructuredCols
                ? 'OrderId, TableId, OpenedAt, Note, IsKitchenReady, IsPaymentRequested, OrderItems(OrderItemId, ItemId, Quantity, UnitPrice, Note, AddedAt, IsDeleted, ItemStatus, IsDamageFee, MenuItems(CategoryId)), DiningTables!inner(BranchId)'
                : 'OrderId, TableId, OpenedAt, Note, OrderItems(OrderItemId, ItemId, Quantity, UnitPrice, Note, AddedAt, IsDeleted, MenuItems(CategoryId)), DiningTables!inner(BranchId)';
            var liveQuery = Supabase.instance.client
                .from('Orders')
                .select(cols)
                .eq('Status', 0);
            if (branchId != null) {
              liveQuery = liveQuery.eq('DiningTables.BranchId', branchId);
            }
            return await liveQuery.order('OpenedAt', ascending: false);
          }

          List<dynamic> openRows;
          try {
            openRows = await runLiveQuery(true);
          } on PostgrestException catch (pe) {
            if (pe.code == '42703' || pe.code == 'PGRST204') {
              openRows = await runLiveQuery(false);
            } else {
              rethrow;
            }
          }

          final tableNameById = {
            for (final t in fetchedTables) t.tableId: t.tableName,
          };

          for (final row in openRows) {
            final primaryId = (row['TableId'] as num?)?.toInt();
            final orderId = (row['OrderId'] as num?)?.toInt();
            if (primaryId == null || orderId == null) continue;

            final note = row['Note']?.toString();
            final openedAt = TimeUtils.parseServerToLocal(row['OpenedAt']);

            final rawItems = (row['OrderItems'] as List? ?? [])
                .where((i) => i is Map && i['IsDeleted'] != true)
                .map((i) => OrderItem.fromJson(Map<String, dynamic>.from(i as Map)))
                .toList();

            double subtotal = 0.0;
            int totalFoodItems = 0;
            int doneFoodItems = 0;
            int overdueFoodItems = 0;

            for (final item in rawItems) {
              subtotal += item.lineTotal;
              if (item.isDamageFee) continue;
              totalFoodItems++;
              if (item.isDone) {
                doneFoodItems++;
              } else {
                final sla = SlowDishService.evaluateItemSla(
                  item,
                  orderOpenedAt: openedAt,
                );
                if (sla.isOverdue) overdueFoodItems++;
              }
            }

            final summary = TableLiveSummary(
              orderId: orderId,
              openedAt: openedAt,
              subtotal: subtotal,
              totalItems: totalFoodItems,
              doneItems: doneFoodItems,
              overdueItems: overdueFoodItems,
              isBillRequested: (row['IsPaymentRequested'] == true) ||
                  AiTracker.isPaymentRequested(note),
              isKitchenReady: (row['IsKitchenReady'] == true) ||
                  AiTracker.isKitchenReady(note) ||
                  (totalFoodItems > 0 && doneFoodItems == totalFoodItems),
            );

            final existingPrimary = nextSummaries[primaryId];
            if (existingPrimary == null ||
                (existingPrimary.totalItems == 0 && summary.totalItems > 0)) {
              nextSummaries[primaryId] = summary;
            }

            final secIds = AiTracker.extractMergedTableIds(note);
            if (secIds.isNotEmpty) {
              final names = <String>[];
              for (final sid in secIds) {
                if (sid == primaryId) continue;
                nextSecToPrimary[sid] = primaryId;
                nextSummaries.putIfAbsent(sid, () => summary);
                names.add(tableNameById[sid] ?? 'Bàn #$sid');
              }
              if (names.isNotEmpty) {
                nextMergedNames[primaryId] = names;
              }
            }
          }
        } catch (_) {}
        _secondaryToPrimaryTableId = nextSecToPrimary;
        _mergedTableNamesByPrimary = nextMergedNames;
        _liveSummariesByTable = nextSummaries;
      } else {
        _errorMessage = tableResult.error ?? 'Lỗi khi tải danh sách bàn';
      }
    } catch (e) {
      _errorMessage = ErrorHandler.formatError(e);
    } finally {
      _isLoading = false;
      notifyListeners();
      if (_pendingReload) {
        _pendingReload = false;
        loadTables(branchId: _currentBranchId, showLoading: false);
      }
    }
  }

  // Cập nhật trạng thái bàn cục bộ trước khi đồng bộ lại từ API
  void updateTableStatus(int tableId, int newStatus) {
    final index = _tables.indexWhere((t) => t.tableId == tableId);
    if (index != -1) {
      final oldTable = _tables[index];
      _tables[index] = DiningTable(
        tableId: oldTable.tableId,
        tableName: oldTable.tableName,
        capacity: oldTable.capacity,
        status: newStatus,
        isActive: oldTable.isActive,
        branchId: oldTable.branchId,
      );
      notifyListeners();
    }
  }
}
