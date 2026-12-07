import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/time_utils.dart';
import 'order_item.dart';

class OrderModel {
  final int orderId;
  final int tableId;
  final String tableName;
  final int accountId;
  final String staffName;
  final int status; // 0=Open, 1=Paid, 2=Cancelled
  final DateTime openedAt;
  final DateTime? closedAt;
  final String? note;
  final double subtotal;
  final List<OrderItem> items;
  final int? branchId;

  // Cột cấu trúc (tương thích ngược với tag trong Note)
  final bool? _isKitchenReadyCol;
  final bool? _isPaymentRequestedCol;
  final double? _slaCompPercentCol;
  final String? _customerPhoneCol;
  final int? _mergeSplitCountCol;

  List<int> get mergedTableIds => AiTracker.extractMergedTableIds(note);

  List<OrderItem> get foodItems =>
      items.where((i) => !i.isDeleted && !i.isDamageFee).toList();

  List<OrderItem> get damageFeeItems =>
      items.where((i) => !i.isDeleted && i.isDamageFee).toList();

  double get foodSubtotal =>
      foodItems.fold(0.0, (sum, item) => sum + item.lineTotal);

  double get damageFeeTotal =>
      damageFeeItems.fold(0.0, (sum, item) => sum + item.lineTotal);

  bool get isKitchenReady =>
      (_isKitchenReadyCol == true) || AiTracker.isKitchenReady(note);

  bool get isPaymentRequested =>
      (_isPaymentRequestedCol == true) || AiTracker.isPaymentRequested(note);

  double get slaCompPercent {
    final colVal = _slaCompPercentCol ?? 0.0;
    return colVal > 0 ? colVal : AiTracker.extractSlaCompPercent(note);
  }

  String? get customerPhone {
    final colVal = _customerPhoneCol?.trim();
    if (colVal != null && colVal.isNotEmpty) return colVal;
    return AiTracker.extractCustomerPhone(note);
  }

  int get mergeSplitCount {
    final colVal = _mergeSplitCountCol ?? 0;
    final tagVal = AiTracker.extractMergeSplitCount(note);
    return colVal > tagVal ? colVal : tagVal;
  }

  OrderModel({
    required this.orderId,
    required this.tableId,
    required this.tableName,
    required this.accountId,
    required this.staffName,
    required this.status,
    required this.openedAt,
    this.closedAt,
    this.note,
    required this.subtotal,
    required this.items,
    this.branchId,
    bool? isKitchenReady,
    bool? isPaymentRequested,
    double? slaCompPercent,
    String? customerPhone,
    int? mergeSplitCount,
  })  : _isKitchenReadyCol = isKitchenReady,
        _isPaymentRequestedCol = isPaymentRequested,
        _slaCompPercentCol = slaCompPercent,
        _customerPhoneCol = customerPhone,
        _mergeSplitCountCol = mergeSplitCount;

  factory OrderModel.fromJson(Map<String, dynamic> json) {
    final itemsList = (json['items'] ?? json['OrderItems'] ?? []) as List;
    final parsedItems = itemsList.map((i) => OrderItem.fromJson(i)).toList();

    // Tự động tính toán subtotal nếu không được trả về từ DB
    final double computedSubtotal = parsedItems
        .where((item) => !item.isDeleted)
        .fold(0.0, (sum, item) => sum + item.lineTotal);

    final rawIsKitchenReady =
        json['isKitchenReady'] ?? json['IsKitchenReady'];
    final rawIsPaymentRequested =
        json['isPaymentRequested'] ?? json['IsPaymentRequested'];
    final rawSlaComp = json['slaCompPercent'] ?? json['SlaCompPercent'];
    final rawCustomerPhone = json['customerPhone'] ?? json['CustomerPhone'];
    final rawMergeSplitCount =
        json['mergeSplitCount'] ?? json['MergeSplitCount'];

    return OrderModel(
      orderId:   json['orderId']   ?? json['OrderId']   ?? 0,
      tableId:   json['tableId']   ?? json['TableId']   ?? 0,
      tableName: json['tableName'] ?? json['TableName'] ??
                 (json['DiningTables'] as Map?)?['TableName'] ?? '',
      accountId: json['accountId'] ?? json['AccountId'] ?? 0,
      staffName: json['staffName'] ?? json['StaffName'] ??
                 (json['Accounts'] as Map?)?['FullName']  ?? '',
      status:    json['status']    ?? json['Status']    ?? 0,
      openedAt:  TimeUtils.parseServerToLocal(
        json['openedAt'] ?? json['OpenedAt'],
      ),
      closedAt:  TimeUtils.tryParseServerToLocal(
        json['closedAt'] ?? json['ClosedAt'],
      ),
      note:      json['note'] ?? json['Note'],
      subtotal:  (json['subtotal'] ?? json['Subtotal'] ?? computedSubtotal).toDouble(),
      items:     parsedItems,
      branchId:  json['branchId']  ?? json['BranchId']  ??
                 (json['DiningTables'] as Map?)?['BranchId'],
      isKitchenReady:
          rawIsKitchenReady is bool ? rawIsKitchenReady : null,
      isPaymentRequested:
          rawIsPaymentRequested is bool ? rawIsPaymentRequested : null,
      slaCompPercent: (rawSlaComp as num?)?.toDouble(),
      customerPhone: rawCustomerPhone?.toString(),
      mergeSplitCount: (rawMergeSplitCount as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'orderId': orderId,
      'tableId': tableId,
      'tableName': tableName,
      'accountId': accountId,
      'staffName': staffName,
      'status': status,
      'openedAt': openedAt.toIso8601String(),
      'closedAt': closedAt?.toIso8601String(),
      'note': note,
      'subtotal': subtotal,
      'items': items.map((i) => i.toJson()).toList(),
      'branchId': branchId,
    };
  }
}
