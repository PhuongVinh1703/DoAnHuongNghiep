import 'dart:async';
import 'package:flutter/material.dart';
import 'package:doanquanlyquananai_mobileapp/core/network/api_response.dart';
import 'package:doanquanlyquananai_mobileapp/services/dashboard_service.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/error_handler.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

double _parseDouble(dynamic value) {
  if (value == null) return 0.0;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value) ?? 0.0;
  return 0.0;
}

int _parseInt(dynamic value) {
  if (value == null) return 0;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? 0;
  return 0;
}

class DashboardSummary {
  final double totalRevenue;
  final int totalInvoices;
  final double avgOrderValue;
  final int openOrders;
  final int unresolvedAlerts;

  DashboardSummary({
    required this.totalRevenue,
    required this.totalInvoices,
    required this.avgOrderValue,
    required this.openOrders,
    required this.unresolvedAlerts,
  });

  factory DashboardSummary.fromJson(Map<String, dynamic> json) {
    return DashboardSummary(
      totalRevenue: _parseDouble(json['totalRevenue'] ?? json['TotalRevenue']),
      totalInvoices: _parseInt(json['totalInvoices'] ?? json['TotalInvoices']),
      avgOrderValue: _parseDouble(
        json['avgOrderValue'] ?? json['AvgOrderValue'],
      ),
      openOrders: _parseInt(json['openOrders'] ?? json['OpenOrders']),
      unresolvedAlerts: _parseInt(
        json['unresolvedAlerts'] ?? json['UnresolvedAlerts'],
      ),
    );
  }
}

class DashboardTopItem {
  final int itemId;
  final String itemName;
  final int totalQty;
  final double totalRevenue;

  DashboardTopItem({
    required this.itemId,
    required this.itemName,
    required this.totalQty,
    required this.totalRevenue,
  });

  factory DashboardTopItem.fromJson(Map<String, dynamic> json) {
    return DashboardTopItem(
      itemId: _parseInt(json['itemId'] ?? json['ItemId']),
      itemName: (json['itemName'] ?? json['ItemName'] ?? '').toString(),
      totalQty: _parseInt(json['totalQty'] ?? json['TotalQty']),
      totalRevenue: _parseDouble(json['totalRevenue'] ?? json['TotalRevenue']),
    );
  }
}

class DashboardRevenueDay {
  final DateTime date;
  final double revenue;
  final int count;

  DashboardRevenueDay({
    required this.date,
    required this.revenue,
    required this.count,
  });

  factory DashboardRevenueDay.fromJson(Map<String, dynamic> json) {
    return DashboardRevenueDay(
      date: DateTime.parse(
        json['date'] ?? json['Date'] ?? DateTime.now().toIso8601String(),
      ),
      revenue: _parseDouble(json['revenue'] ?? json['Revenue']),
      count: _parseInt(json['count'] ?? json['Count']),
    );
  }
}

class DashboardProvider extends ChangeNotifier {
  DashboardSummary? summary;
  List<DashboardTopItem> topItems = [];
  List<DashboardRevenueDay> revenueDays = [];

  bool isLoading = false;
  String? errorMessage;

  DateTime? fromDate;
  DateTime? toDate;

  DashboardProvider();

  int? _lastBranchId;
  RealtimeChannel? _realtimeChannel;
  Timer? _debounceTimer;

  void _scheduleRealtimeRefresh() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 400), () {
      loadDashboardData(branchId: _lastBranchId, showLoading: false);
    });
  }

  void _subscribeRealtime() {
    if (_realtimeChannel != null) return;
    _realtimeChannel = Supabase.instance.client.channel(
      'dashboard-realtime-channel',
    );

    _realtimeChannel!
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'Invoices',
          callback: (_) => _scheduleRealtimeRefresh(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'InvoiceItems',
          callback: (_) => _scheduleRealtimeRefresh(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'Orders',
          callback: (_) => _scheduleRealtimeRefresh(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'Alerts',
          callback: (_) => _scheduleRealtimeRefresh(),
        );

    _realtimeChannel!.subscribe();
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    if (_realtimeChannel != null) {
      Supabase.instance.client.removeChannel(_realtimeChannel!);
    }
    super.dispose();
  }

  /// Xóa toàn bộ dữ liệu cache khi đăng xuất
  void clear() {
    _debounceTimer?.cancel();
    if (_realtimeChannel != null) {
      Supabase.instance.client.removeChannel(_realtimeChannel!);
      _realtimeChannel = null;
    }
    summary = null;
    topItems = [];
    revenueDays = [];
    isLoading = false;
    errorMessage = null;
    fromDate = null;
    toDate = null;
    _lastBranchId = null;
    notifyListeners();
  }

  static String? _formatRangeStartUtc(DateTime? dt) {
    if (dt == null) return null;
    final localStart = DateTime(dt.year, dt.month, dt.day, 0, 0, 0);
    return localStart.toUtc().toIso8601String();
  }

  static String? _formatRangeEndUtc(DateTime? dt) {
    if (dt == null) return null;
    final isMidnight =
        dt.hour == 0 &&
        dt.minute == 0 &&
        dt.second == 0 &&
        dt.millisecond == 0 &&
        dt.microsecond == 0;
    final localEnd = isMidnight
        ? DateTime(dt.year, dt.month, dt.day, 23, 59, 59, 999)
        : dt.toLocal();
    return localEnd.toUtc().toIso8601String();
  }

  Future<void> loadDashboardData({
    int? branchId,
    DateTime? from,
    DateTime? to,
    bool resetDates = false,
    bool showLoading = true,
  }) async {
    _lastBranchId = branchId;
    _subscribeRealtime();

    if (showLoading) {
      isLoading = true;
      errorMessage = null;
      notifyListeners();
    }

    if (resetDates) {
      fromDate = null;
      toDate = null;
    }
    if (from != null) fromDate = from;
    if (to != null) toDate = to;

    final fromQuery = _formatRangeStartUtc(fromDate);
    final toQuery = _formatRangeEndUtc(toDate);

    try {
      final svc = DashboardService();
      // Tải song song cả 3 báo cáo để tối ưu hiệu năng
      final results = await Future.wait([
        svc.getSummary(
          from: fromQuery,
          to: toQuery,
          branchId: branchId,
        ),
        svc.getTopItems(
          from: fromQuery,
          to: toQuery,
          branchId: branchId,
        ),
        svc.getRevenueByDay(
          from: fromQuery,
          to: toQuery,
          branchId: branchId,
        ),
      ]);

      final sumResult = results[0] as ApiResult<DashboardData>;
      final topResult = results[1] as ApiResult<List<TopItem>>;
      final revResult = results[2] as ApiResult<List<RevenueByDay>>;

      if (sumResult.isSuccess && sumResult.data != null) {
        summary = DashboardSummary(
          totalRevenue: sumResult.data!.totalRevenue,
          totalInvoices: sumResult.data!.totalInvoices,
          avgOrderValue: sumResult.data!.avgOrderValue,
          openOrders: sumResult.data!.openOrders,
          unresolvedAlerts: sumResult.data!.unresolvedAlerts,
        );
      } else {
        errorMessage = sumResult.error;
      }

      if (topResult.isSuccess && topResult.data != null) {
        topItems = topResult.data!
            .map(
              (e) => DashboardTopItem(
                itemId: e.itemId,
                itemName: e.itemName,
                totalQty: e.totalQty,
                totalRevenue: e.totalRevenue,
              ),
            )
            .toList();
      } else {
        errorMessage = errorMessage ?? topResult.error;
      }

      if (revResult.isSuccess && revResult.data != null) {
        revenueDays = revResult.data!
            .map(
              (e) => DashboardRevenueDay(
                date: e.date,
                revenue: e.revenue,
                count: e.invoiceCount,
              ),
            )
            .toList();
      } else {
        errorMessage = errorMessage ?? revResult.error;
      }
    } catch (e) {
      errorMessage = ErrorHandler.formatError(e);
    } finally {
      if (showLoading) {
        isLoading = false;
      }
      notifyListeners();
    }
  }
}
