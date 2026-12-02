import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order_item.dart';
import 'package:doanquanlyquananai_mobileapp/models/table/dining_table.dart';
import 'package:doanquanlyquananai_mobileapp/screens/staff/staff_tables_screen.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      anonKey: 'test-anon-key',
    );
  });

  DiningTable buildTable() => DiningTable(
        tableId: 12,
        tableName: 'Bàn 12',
        capacity: 4,
        status: 1,
        isActive: true,
      );

  OrderModel buildOrder({bool billRequested = false}) {
    final items = <OrderItem>[
      OrderItem(
        orderItemId: 1,
        itemId: 1,
        itemName: 'Phở bò tái chín đặc biệt',
        quantity: 2,
        unitPrice: 85000,
        lineTotal: 170000,
        note: 'Không hành [DONE]',
      ),
      OrderItem(
        orderItemId: 2,
        itemId: 2,
        itemName: 'Trà đào cam sả',
        quantity: 3,
        unitPrice: 35000,
        lineTotal: 105000,
      ),
    ];
    return OrderModel(
      orderId: 987,
      tableId: 12,
      tableName: 'Bàn 12',
      accountId: 7,
      staffName: 'Phục vụ',
      status: 0,
      openedAt: DateTime(2026, 1, 5, 18, 30),
      note: billRequested ? AiTracker.billReqTag : null,
      subtotal: 275000,
      items: items,
    );
  }

  Future<void> pumpSheet(
    WidgetTester tester, {
    required Size size,
    bool billRequested = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: TableOrderSummarySheet(
              table: buildTable(),
              order: buildOrder(billRequested: billRequested),
              userRole: 1,
              onAddMoreItems: () {},
              onRequestBillOrCheckout: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('mở lại bàn đã gọi món hiển thị tổng kết đơn, không ném lỗi layout', (
    tester,
  ) async {
    await pumpSheet(tester, size: const Size(360, 690));

    expect(tester.takeException(), isNull);
    expect(find.text('DANH SÁCH MÓN BÀN ĐÃ GỌI'), findsOneWidget);
  });

  testWidgets('tổng kết đơn có nhãn đã báo bill vẫn vừa trên máy 320dp', (
    tester,
  ) async {
    await pumpSheet(tester, size: const Size(320, 640), billRequested: true);

    expect(tester.takeException(), isNull);
    expect(find.text('💳 Đã báo bill'), findsOneWidget);
  });
}
