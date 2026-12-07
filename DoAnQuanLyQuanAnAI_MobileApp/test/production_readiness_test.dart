import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:doanquanlyquananai_mobileapp/config/app_config.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/receipt_formatter.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/time_utils.dart';
import 'package:doanquanlyquananai_mobileapp/models/invoice/checkout_response.dart';
import 'package:doanquanlyquananai_mobileapp/models/invoice/invoice.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/screens/staff/invoice_success_screen.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_theme.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/connectivity_banner.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/customer/simulated_payment_sheet.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    try {
      await Supabase.initialize(
        url: AppConfig.supabaseUrl,
        anonKey: AppConfig.supabaseAnonKey,
      );
    } catch (_) {}
  });

  group('AppConfig tests', () {
    test('provides valid defaults and builds VietQR URL cleanly', () {
      expect(AppConfig.supabaseUrl, startsWith('https://'));
      expect(AppConfig.supabaseAnonKey, isNotEmpty);
      expect(AppConfig.aiBaseUrl, startsWith('https://'));

      final qrUrl = AppConfig.buildVietQrUrl(
        amount: 250000,
        addInfo: 'RR BILL INV-001',
      );
      final uri = Uri.parse(qrUrl);
      expect(uri.host, 'img.vietqr.io');
      expect(uri.queryParameters['amount'], '250000');
      expect(uri.queryParameters['addInfo'], 'RR BILL INV-001');
      expect(uri.queryParameters['accountName'], AppConfig.vietQrAccountName);
    });
  });

  group('TimeUtils UTC normalization tests', () {
    test('parses Z, naive UTC, and +07:00 timestamps to identical local DateTime', () {
      final expectedLocal = DateTime.utc(2026, 12, 6, 3, 15, 30).toLocal();

      final fromZ = TimeUtils.parseServerToLocal('2026-12-06T03:15:30.000Z');
      final fromNaive = TimeUtils.parseServerToLocal('2026-12-06T03:15:30.000');
      final fromOffset = TimeUtils.parseServerToLocal('2026-12-06T10:15:30.000+07:00');

      expect(fromZ, equals(expectedLocal));
      expect(fromNaive, equals(expectedLocal));
      expect(fromOffset, equals(expectedLocal));
      expect(TimeUtils.tryParseServerToLocal(''), isNull);
    });
  });

  group('Structured Order/OrderItem columns & Note tag fallback', () {
    test('prefers structured columns when present', () {
      final order = OrderModel.fromJson({
        'OrderId': 101,
        'TableId': 5,
        'AccountId': 2,
        'Status': 0,
        'OpenedAt': '2026-12-06T02:00:00Z',
        'Note': '',
        'IsKitchenReady': true,
        'IsPaymentRequested': true,
        'SlaCompPercent': 15,
        'CustomerPhone': '0912345678',
        'MergeSplitCount': 3,
        'OrderItems': [
          {
            'OrderItemId': 11,
            'ItemId': 7,
            'Quantity': 2,
            'UnitPrice': 50000,
            'Note': '',
            'IsDeleted': false,
            'IsUrged': true,
            'IsDamageFee': true,
          },
        ],
      });

      expect(order.isKitchenReady, isTrue);
      expect(order.isPaymentRequested, isTrue);
      expect(order.slaCompPercent, 15.0);
      expect(order.customerPhone, '0912345678');
      expect(order.mergeSplitCount, 3);
      expect(order.items.single.isUrged, isTrue);
      expect(order.items.single.isDamageFee, isTrue);
    });

    test('falls back to legacy AiTracker Note tags when structured columns are absent', () {
      final order = OrderModel.fromJson({
        'OrderId': 102,
        'TableId': 6,
        'AccountId': 2,
        'Status': 0,
        'OpenedAt': '2026-12-06T02:00:00Z',
        'Note': '[KDS_READY] [BILL_REQ] [SLACOMP:10] [CUS_PHONE:0988777666] [MS_CNT:2]',
        'OrderItems': [
          {
            'OrderItemId': 12,
            'ItemId': 8,
            'Quantity': 1,
            'UnitPrice': 35000,
            'Note': 'Ít đá [URGE] [DAMAGE_FEE]',
          },
        ],
      });

      expect(order.isKitchenReady, isTrue);
      expect(order.isPaymentRequested, isTrue);
      expect(order.slaCompPercent, 10.0);
      expect(order.customerPhone, '0988777666');
      expect(order.mergeSplitCount, 2);
      expect(order.items.single.isUrged, isTrue);
      expect(order.items.single.isDamageFee, isTrue);
    });
  });

  group('ReceiptFormatter tests', () {
    test('formats thermal receipt with invoice details, items, discount, VAT, and total', () {
      final receipt = ReceiptFormatter.formatThermalReceipt(
        invoiceNo: 'INV-20261206-001',
        paidAt: DateTime(2026, 12, 6, 19, 30),
        tableName: 'Bàn 07',
        staffName: 'Nguyễn Văn A',
        paymentMethodLabel: 'QR',
        subtotal: 200000,
        discountAmount: 20000,
        discountPercent: 10,
        vatAmount: 14400,
        vatPercent: 8,
        totalAmount: 194400,
        customerName: 'Trần Thị B',
        earnedPoints: 1,
        items: [
          InvoiceItem(
            invoiceItemId: 1,
            itemName: 'Lẩu Hải Sản',
            quantity: 1,
            unitPrice: 200000,
            lineTotal: 200000,
          ),
        ],
      );

      expect(receipt, contains('INV-20261206-001'));
      expect(receipt, contains('Lẩu Hải Sản'));
      expect(receipt, contains('Giam gia (10%):'));
      expect(receipt, contains('VAT (8%):'));
      expect(receipt, contains('TONG CONG:'));
      expect(receipt, contains('194.400'));
    });
  });

  group('UI widgets: InvoiceSuccessScreen, SimulatedPaymentSheet & ConnectivityBanner', () {
    testWidgets('InvoiceSuccessScreen shows thermal receipt button on 320dp screen without overflow', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final resp = CheckoutResponse(
        invoiceId: 0,
        invoiceNo: 'INV-TEST-320',
        totalAmount: 150000,
        earnedPoints: 1,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: ConnectivityBanner(
            child: InvoiceSuccessScreen(response: resp),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final receiptBtn = find.text('Xem & Sao chép hóa đơn in');
      expect(receiptBtn, findsOneWidget);

      await tester.ensureVisible(receiptBtn);
      await tester.tap(receiptBtn);
      await tester.pumpAndSettle();

      expect(find.text('Hóa đơn in nhiệt (58mm)'), findsOneWidget);
      expect(find.textContaining('INV-TEST-320'), findsWidgets);
    });

    testWidgets('SimulatedPaymentSheet displays SANDBOX badge in sandbox and blocks MoMo simulation in production mode', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              child: SimulatedPaymentSheet(
                amount: 120000,
                paymentMethod: 'MoMo',
                addInfo: 'TEST1',
                isSandboxOverride: true,
                onSuccess: () {},
                onCancel: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('MÔI TRƯỜNG THỬ NGHIỆM (SANDBOX)'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              child: SimulatedPaymentSheet(
                amount: 120000,
                paymentMethod: 'MoMo',
                addInfo: 'TEST2',
                isSandboxOverride: false,
                onSuccess: () {},
                onCancel: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('MÔI TRƯỜNG THỬ NGHIỆM (SANDBOX)'), findsNothing);
      expect(
        find.text('Cổng MoMo chưa kích hoạt SDK thương mại'),
        findsOneWidget,
      );
      expect(find.text('Chuyển sang phương thức VietQR'), findsOneWidget);
    });
  });
}
