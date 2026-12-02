import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/screens/staff/checkout_screen.dart';
import 'package:doanquanlyquananai_mobileapp/services/order_provider.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      anonKey: 'test-anon-key',
    );
  });

  testWidgets('empty order cannot be confirmed at checkout', (tester) async {
    final order = OrderModel(
      orderId: 4,
      tableId: 6,
      tableName: 'Bàn 6',
      accountId: 3,
      staffName: 'Phục vụ',
      status: 0,
      openedAt: DateTime(2025),
      subtotal: 0,
      items: const [],
    );

    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => OrderProvider(),
        child: MaterialApp(home: CheckoutScreen(order: order)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Xác Nhận Thanh Toán'), findsNothing);
    expect(
      find.text(
        'Đơn hàng chưa có món nào. Hãy quay lại bàn và thêm món trước khi thanh toán.',
      ),
      findsOneWidget,
    );
    expect(find.text('Quay lại chọn món'), findsOneWidget);
  });
}
