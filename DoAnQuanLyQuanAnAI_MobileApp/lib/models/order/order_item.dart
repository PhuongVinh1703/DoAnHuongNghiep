import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/time_utils.dart';

class OrderItem {
  final int orderItemId;
  final int itemId;
  final String itemName;
  final String? emoji;
  final String? imagePath;
  int quantity;
  final double unitPrice;
  final double lineTotal;
  final String? note;
  final bool isDeleted;
  final DateTime? addedAt;
  final int? categoryId;
  final bool? _isUrgedCol;
  final bool? _isDamageFeeCol;
  final int? _itemStatusCol;
  final DateTime? cookingStartedAt;
  final DateTime? readyAt;
  final DateTime? servedAt;

  OrderItem({
    required this.orderItemId,
    required this.itemId,
    required this.itemName,
    this.emoji,
    this.imagePath,
    required this.quantity,
    required this.unitPrice,
    required this.lineTotal,
    this.note,
    this.isDeleted = false,
    this.addedAt,
    this.categoryId,
    bool? isUrged,
    bool? isDamageFee,
    int? itemStatus,
    this.cookingStartedAt,
    this.readyAt,
    this.servedAt,
  })  : _isUrgedCol = isUrged,
        _isDamageFeeCol = isDamageFee,
        _itemStatusCol = itemStatus;

  bool get isDamageFee =>
      (_isDamageFeeCol == true) || AiTracker.isDamageFeeItem(note);
  bool get isUrged => (_isUrgedCol == true) || AiTracker.isItemUrged(note);
  bool get isCooking => _itemStatusCol == 1 || AiTracker.isItemCooking(note);
  bool get isDone =>
      (_itemStatusCol != null && _itemStatusCol >= 2) ||
      AiTracker.isItemDone(note);

  /// Trạng thái chế biến thống nhất: 0=Chờ, 1=Đang nấu, 2=Đã xong, 3=Đã phục vụ
  int get effectiveItemStatus {
    if (_itemStatusCol != null && _itemStatusCol > 0) return _itemStatusCol;
    if (AiTracker.isItemDone(note)) return 2;
    if (AiTracker.isItemCooking(note)) return 1;
    return 0;
  }

  factory OrderItem.fromJson(Map<String, dynamic> json) {
    final double uPrice =
        (json['unitPrice'] ?? json['UnitPrice'] ?? 0).toDouble();
    final int qty = json['quantity'] ?? json['Quantity'] ?? 1;
    final menuMap = json['MenuItems'] as Map?;
    final rawAddedAt = (json['addedAt'] ?? json['AddedAt'])?.toString();
    final rawCategory = json['categoryId'] ??
        json['CategoryId'] ??
        menuMap?['CategoryId'] ??
        menuMap?['categoryId'];
    final rawIsUrged = json['isUrged'] ?? json['IsUrged'];
    final rawIsDamageFee = json['isDamageFee'] ?? json['IsDamageFee'];
    final rawItemStatus = json['itemStatus'] ?? json['ItemStatus'];
    return OrderItem(
      orderItemId: json['orderItemId'] ?? json['OrderItemId'] ?? 0,
      itemId: json['itemId'] ?? json['ItemId'] ?? 0,
      itemName: json['itemName'] ??
          json['ItemName'] ??
          menuMap?['Name'] ??
          menuMap?['name'] ??
          '',
      emoji: json['emoji'] ?? json['Emoji'] ?? menuMap?['Emoji'] ?? menuMap?['emoji'],
      imagePath: json['imagePath'] ??
          json['ImagePath'] ??
          menuMap?['ImagePath'] ??
          menuMap?['imagePath'],
      quantity: qty,
      unitPrice: uPrice,
      lineTotal:
          (json['lineTotal'] ?? json['LineTotal'] ?? uPrice * qty).toDouble(),
      note: json['note'] ?? json['Note'],
      isDeleted: json['isDeleted'] ?? json['IsDeleted'] ?? false,
      addedAt: TimeUtils.tryParseServerToLocal(rawAddedAt),
      categoryId: (rawCategory as num?)?.toInt(),
      isUrged: rawIsUrged is bool ? rawIsUrged : null,
      isDamageFee: rawIsDamageFee is bool ? rawIsDamageFee : null,
      itemStatus: (rawItemStatus as num?)?.toInt(),
      cookingStartedAt: TimeUtils.tryParseServerToLocal(
        json['cookingStartedAt'] ?? json['CookingStartedAt'],
      ),
      readyAt: TimeUtils.tryParseServerToLocal(
        json['readyAt'] ?? json['ReadyAt'],
      ),
      servedAt: TimeUtils.tryParseServerToLocal(
        json['servedAt'] ?? json['ServedAt'],
      ),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'orderItemId': orderItemId,
      'itemId': itemId,
      'itemName': itemName,
      'emoji': emoji,
      'imagePath': imagePath,
      'quantity': quantity,
      'unitPrice': unitPrice,
      'lineTotal': lineTotal,
      'note': note,
      'isDeleted': isDeleted,
      'addedAt': addedAt?.toIso8601String(),
      'categoryId': categoryId,
      'itemStatus': effectiveItemStatus,
      'cookingStartedAt': cookingStartedAt?.toIso8601String(),
      'readyAt': readyAt?.toIso8601String(),
      'servedAt': servedAt?.toIso8601String(),
    };
  }
}
