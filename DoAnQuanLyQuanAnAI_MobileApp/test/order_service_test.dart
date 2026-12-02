import 'package:flutter_test/flutter_test.dart';
import 'package:doanquanlyquananai_mobileapp/services/order_service.dart';

Map<String, dynamic> _order(int id, List<Map<String, dynamic>> items) => {
  'OrderId': id,
  'TableId': 9,
  'AccountId': 2,
  'Status': 0,
  'OpenedAt': DateTime(2025, 1, id).toIso8601String(),
  'OrderItems': items,
};

void main() {
  test('selects an older open order with items over a newer empty draft', () {
    final selected = OrderService.selectOpenOrderPayload([
      _order(3, const []),
      _order(2, [
        {'OrderItemId': 12, 'IsDeleted': false},
      ]),
    ]);

    expect(selected?['OrderId'], 2);
  });

  test('treats a null IsDeleted flag as an active historical item', () {
    final selected = OrderService.selectOpenOrderPayload([
      _order(1, [
        {'OrderItemId': 11, 'IsDeleted': null},
      ]),
    ]);

    expect((selected?['OrderItems'] as List).length, 1);
  });
}
