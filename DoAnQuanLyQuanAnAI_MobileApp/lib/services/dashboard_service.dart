import 'package:doanquanlyquananai_mobileapp/core/network/api_response.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/services/asset_damage_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class DashboardData {
  final double totalRevenue;
  final int totalInvoices;
  final double avgOrderValue;
  final int openOrders;
  final int unresolvedAlerts;

  const DashboardData({
    required this.totalRevenue,
    required this.totalInvoices,
    required this.avgOrderValue,
    required this.openOrders,
    required this.unresolvedAlerts,
  });

  factory DashboardData.fromJson(Map<String, dynamic> json) => DashboardData(
    totalRevenue:    (json['totalRevenue'] ?? 0).toDouble(),
    totalInvoices:   json['totalInvoices'] ?? 0,
    avgOrderValue:   (json['avgOrderValue'] ?? 0).toDouble(),
    openOrders:      json['openOrders'] ?? 0,
    unresolvedAlerts: json['unresolvedAlerts'] ?? 0,
  );
}

class TopItem {
  final int itemId;
  final String itemName;
  final int totalQty;
  final double totalRevenue;

  const TopItem({
    required this.itemId,
    required this.itemName,
    required this.totalQty,
    required this.totalRevenue,
  });

  factory TopItem.fromJson(Map<String, dynamic> json) => TopItem(
    itemId:       json['itemId'] ?? 0,
    itemName:     json['itemName'] ?? '',
    totalQty:     json['totalQty'] ?? 0,
    totalRevenue: (json['totalRevenue'] ?? 0).toDouble(),
  );
}

class RevenueByDay {
  final DateTime date;
  final double revenue;
  final int invoiceCount;

  const RevenueByDay({
    required this.date,
    required this.revenue,
    required this.invoiceCount,
  });

  factory RevenueByDay.fromJson(Map<String, dynamic> json) => RevenueByDay(
    date:         DateTime.parse(json['date']),
    revenue:      (json['revenue'] ?? 0).toDouble(),
    invoiceCount: json['invoiceCount'] ?? 0,
  );
}

class DashboardService {
  final _db = Supabase.instance.client;
  static const int _pageSize = 1000;

  /// Chuẩn hóa mốc thời gian lọc sang UTC ISO8601 để khớp cột PaidAt (lưu giờ UTC trên Supabase).
  /// Nếu mốc `to` truyền vào ở 00:00:00.000 (chỉ chọn ngày), tự động mở rộng tới 23:59:59.999 cuối ngày.
  static String? normalizeDateBound(String? raw, {required bool isEnd}) {
    if (raw == null || raw.trim().isEmpty) return null;
    final trimmed = raw.trim();
    final hasExplicitTz =
        trimmed.endsWith('Z') || RegExp(r'[+-]\d{2}:?\d{2}$').hasMatch(trimmed);
    final parsed = DateTime.tryParse(trimmed);
    if (parsed == null) return raw;

    if (hasExplicitTz) {
      return parsed.toUtc().toIso8601String();
    }

    // Chuỗi local naive từ DateTime.toIso8601String()
    var localDt = parsed;
    if (isEnd &&
        localDt.hour == 0 &&
        localDt.minute == 0 &&
        localDt.second == 0 &&
        localDt.millisecond == 0 &&
        localDt.microsecond == 0) {
      localDt = DateTime(
        localDt.year,
        localDt.month,
        localDt.day,
        23,
        59,
        59,
        999,
      );
    }
    return localDt.toUtc().toIso8601String();
  }

  /// Parse mốc PaidAt từ DB (cột timestamp không hậu tố Z nhưng lưu theo UTC) về giờ local.
  static DateTime parseServerUtcToLocal(dynamic raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty) return DateTime.now();
    final hasExplicitTz =
        s.endsWith('Z') || RegExp(r'[+-]\d{2}:?\d{2}$').hasMatch(s);
    final normalized = hasExplicitTz ? s : '${s}Z';
    return (DateTime.tryParse(normalized) ?? DateTime.now()).toLocal();
  }

  /// Phân trang tự động vượt giới hạn 1.000 dòng mặc định của PostgREST.
  Future<List<Map<String, dynamic>>> _fetchAllPages(
    Future<List<dynamic>> Function(int from, int to) pageFetcher,
  ) async {
    final allRows = <Map<String, dynamic>>[];
    int offset = 0;
    while (true) {
      final batch = await pageFetcher(offset, offset + _pageSize - 1);
      allRows.addAll(batch.cast<Map<String, dynamic>>());
      if (batch.length < _pageSize) break;
      offset += _pageSize;
    }
    return allRows;
  }

  Future<ApiResult<DashboardData>> getSummary({
    String? from,
    String? to,
    int? branchId,
  }) async {
    try {
      final fromBound = normalizeDateBound(from, isEnd: false);
      final toBound = normalizeDateBound(to, isEnd: true);

      // 1. Lấy dữ liệu hóa đơn (phân trang đầy đủ)
      final invoices = await _fetchAllPages((start, end) {
        var invQuery = _db
            .from('Invoices')
            .select('InvoiceId, TotalAmount, PaidAt, DiningTables!inner(BranchId)');
        if (fromBound != null) invQuery = invQuery.gte('PaidAt', fromBound);
        if (toBound != null) invQuery = invQuery.lte('PaidAt', toBound);
        if (branchId != null) {
          invQuery = invQuery.eq('DiningTables.BranchId', branchId);
        }
        return invQuery.order('InvoiceId', ascending: true).range(start, end);
      });

      double totalRevenue = 0;
      int totalInvoices = invoices.length;
      for (var inv in invoices) {
        totalRevenue += (inv['TotalAmount'] as num? ?? 0).toDouble();
      }
      double avgOrderValue =
          totalInvoices > 0 ? totalRevenue / totalInvoices : 0;

      // 2. Lấy số đơn hàng đang phục vụ (Status = 0)
      final openOrdersList = await _fetchAllPages((start, end) {
        var orderQuery = _db
            .from('Orders')
            .select('OrderId, DiningTables!inner(BranchId)')
            .eq('Status', 0);
        if (branchId != null) {
          orderQuery = orderQuery.eq('DiningTables.BranchId', branchId);
        }
        return orderQuery.order('OrderId', ascending: true).range(start, end);
      });
      int openOrders = openOrdersList.length;

      // 3. Lấy số cảnh báo chưa giải quyết (IsResolved = false), lọc chặt theo chi nhánh
      final alertsList = await _fetchAllPages((start, end) {
        return _db
            .from('Alerts')
            .select('AlertId, Orders(DiningTables(BranchId))')
            .eq('IsResolved', false)
            .order('AlertId', ascending: true)
            .range(start, end);
      });
      int unresolvedAlerts = alertsList.where((a) {
        if (branchId == null) return true;
        final order = a['Orders'] as Map?;
        final table = order?['DiningTables'] as Map?;
        final alertBranchId = table?['BranchId'] as int?;
        return alertBranchId == branchId;
      }).length;

      return ApiResult.success(DashboardData(
        totalRevenue: totalRevenue,
        totalInvoices: totalInvoices,
        avgOrderValue: avgOrderValue,
        openOrders: openOrders,
        unresolvedAlerts: unresolvedAlerts,
      ));
    } catch (e) {
      return ApiResult.failure('Lỗi lấy tổng hợp báo cáo: $e');
    }
  }

  Future<ApiResult<List<RevenueByDay>>> getRevenueByDay({
    String? from,
    String? to,
    int? branchId,
  }) async {
    try {
      final fromBound = normalizeDateBound(from, isEnd: false);
      final toBound = normalizeDateBound(to, isEnd: true);

      final invoices = await _fetchAllPages((start, end) {
        var invQuery = _db
            .from('Invoices')
            .select('InvoiceId, TotalAmount, PaidAt, DiningTables!inner(BranchId)');
        if (fromBound != null) invQuery = invQuery.gte('PaidAt', fromBound);
        if (toBound != null) invQuery = invQuery.lte('PaidAt', toBound);
        if (branchId != null) {
          invQuery = invQuery.eq('DiningTables.BranchId', branchId);
        }
        return invQuery.order('InvoiceId', ascending: true).range(start, end);
      });

      final Map<String, List<double>> revenueByDayMap = {};
      for (var inv in invoices) {
        final paidAtLocal = parseServerUtcToLocal(inv['PaidAt']);
        final dayKey =
            '${paidAtLocal.year.toString().padLeft(4, '0')}-${paidAtLocal.month.toString().padLeft(2, '0')}-${paidAtLocal.day.toString().padLeft(2, '0')}';
        final amount = (inv['TotalAmount'] as num? ?? 0).toDouble();
        revenueByDayMap.putIfAbsent(dayKey, () => []).add(amount);
      }

      final List<RevenueByDay> list = [];
      revenueByDayMap.forEach((day, amounts) {
        double sum = amounts.fold(0.0, (a, b) => a + b);
        list.add(RevenueByDay(
          date: DateTime.parse(day),
          revenue: sum,
          invoiceCount: amounts.length,
        ));
      });
      list.sort((a, b) => a.date.compareTo(b.date));
      return ApiResult.success(list);
    } catch (e) {
      return ApiResult.failure('Lỗi lấy thống kê doanh thu theo ngày: $e');
    }
  }

  Future<ApiResult<List<TopItem>>> getTopItems({
    String? from,
    String? to,
    int top = 10,
    int? branchId,
  }) async {
    try {
      final fromBound = normalizeDateBound(from, isEnd: false);
      final toBound = normalizeDateBound(to, isEnd: true);

      final items = await _fetchAllPages((start, end) {
        var query = _db.from('InvoiceItems').select(
          'InvoiceItemId, ItemId, ItemName, Quantity, UnitPrice, Note, Invoices!inner(PaidAt, DiningTables!inner(BranchId))',
        );
        if (fromBound != null) query = query.gte('Invoices.PaidAt', fromBound);
        if (toBound != null) query = query.lte('Invoices.PaidAt', toBound);
        if (branchId != null) {
          query = query.eq('Invoices.DiningTables.BranchId', branchId);
        }
        return query.order('InvoiceItemId', ascending: true).range(start, end);
      });

      final Map<int, _TempTopItem> map = {};

      for (var it in items) {
        final id = (it['ItemId'] as num?)?.toInt() ?? 0;
        final name = (it['ItemName'] ?? '').toString();
        final note = it['Note']?.toString();
        if (name == AssetDamageService.systemDamageItemName ||
            AiTracker.isDamageFeeItem(note)) {
          continue;
        }
        final qty = (it['Quantity'] as num?)?.toInt() ?? 0;
        final price = (it['UnitPrice'] as num? ?? 0).toDouble();
        final total = price * qty;

        map.update(id, (existing) {
          return _TempTopItem(
            itemId: id,
            itemName: name,
            qty: existing.qty + qty,
            revenue: existing.revenue + total,
          );
        }, ifAbsent: () => _TempTopItem(itemId: id, itemName: name, qty: qty, revenue: total));
      }

      final list = map.values.map((e) => TopItem(
        itemId: e.itemId,
        itemName: e.itemName,
        totalQty: e.qty,
        totalRevenue: e.revenue,
      )).toList();

      list.sort((a, b) => b.totalQty.compareTo(a.totalQty));
      return ApiResult.success(list.take(top).toList());
    } catch (e) {
      return ApiResult.failure('Lỗi lấy món ăn bán chạy: $e');
    }
  }

  Future<ApiResult<Map<String, dynamic>>> getAlertsSummary({int? branchId}) async {
    try {
      final allAlerts = await _fetchAllPages((start, end) {
        return _db
            .from('Alerts')
            .select('AlertId, IsResolved, Orders(DiningTables(BranchId))')
            .order('AlertId', ascending: true)
            .range(start, end);
      });
      final filtered = branchId == null
          ? allAlerts
          : allAlerts.where((a) {
              final order = a['Orders'] as Map?;
              final table = order?['DiningTables'] as Map?;
              return (table?['BranchId'] as int?) == branchId;
            }).toList();
      final unresolvedCount =
          filtered.where((a) => a['IsResolved'] != true).length;
      return ApiResult.success({
        'total': filtered.length,
        'unresolved': unresolvedCount,
      });
    } catch (e) {
      return ApiResult.failure('Lỗi lấy tổng hợp cảnh báo: $e');
    }
  }

  Future<ApiResult<List<Map<String, dynamic>>>> getTablesStatus({int? branchId}) async {
    try {
      var query = _db.from('DiningTables').select('TableId, TableName, Status');
      if (branchId != null) query = query.eq('BranchId', branchId);
      final res = await query.order('TableId');
      
      final list = (res as List).map((e) => {
        'tableId': e['TableId'],
        'tableName': e['TableName'],
        'status': e['Status'],
      }).toList();
      return ApiResult.success(list);
    } catch (e) {
      return ApiResult.failure('Lỗi lấy trạng thái bàn ăn: $e');
    }
  }
}

class _TempTopItem {
  final int itemId;
  final String itemName;
  final int qty;
  final double revenue;

  _TempTopItem({
    required this.itemId,
    required this.itemName,
    required this.qty,
    required this.revenue,
  });
}
