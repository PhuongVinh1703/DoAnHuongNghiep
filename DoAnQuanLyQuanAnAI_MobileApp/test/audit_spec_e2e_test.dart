import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/checkout_calculator.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/receipt_formatter.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/time_utils.dart';
import 'package:doanquanlyquananai_mobileapp/models/invoice/invoice.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order_item.dart';
import 'package:doanquanlyquananai_mobileapp/screens/staff/kds_screen.dart';
import 'package:doanquanlyquananai_mobileapp/services/asset_damage_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/auth_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/invoice_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/slow_dish_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/table_operations_service.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    try {
      await Supabase.initialize(
        url: 'https://usaybsihqbymbemnqzgr.supabase.co',
        anonKey: 'sb_publishable_oDIUjhTQpjEfr2qLZzDkYQ_Dhc4vYmE',
      );
    } catch (_) {}
  });

  group('E2E Checklist — Technical Audit Spec', () {
    test(
      'Scenario 1: Checkout tách bạch món ăn và phụ thu hư hại (không giảm giá & không cộng điểm trên tiền đền bù)',
      () {
        final order = OrderModel(
          orderId: 501,
          tableId: 12,
          tableName: 'Bàn T1-12',
          accountId: 3,
          staffName: 'Nhân viên A',
          status: 0,
          openedAt: DateTime.now().toUtc(),
          subtotal: 250000,
          items: [
            OrderItem(
              orderItemId: 1,
              itemId: 10,
              itemName: 'Bò lúc lắc',
              quantity: 1,
              unitPrice: 200000,
              lineTotal: 200000,
            ),
            OrderItem(
              orderItemId: 2,
              itemId: 99,
              itemName: AssetDamageService.systemDamageItemName,
              quantity: 1,
              unitPrice: 50000,
              lineTotal: 50000,
              note: 'Đền bù: Vỡ ly rượu vang [DAMAGE_FEE] [DMG_ID:7]',
              isDamageFee: true,
              itemStatus: 3,
            ),
          ],
        );

        expect(order.foodSubtotal, 200000);
        expect(order.damageFeeTotal, 50000);
        expect(order.foodItems.length, 1);
        expect(order.damageFeeItems.length, 1);

        final breakdown = CheckoutCalculator.calculate(
          foodSubtotal: order.foodSubtotal,
          damageFeeTotal: order.damageFeeTotal,
          voucherOrCampaignPercent: 10.0,
          vatPercent: 0.0,
        );

        // Giảm 10% chỉ áp trên 200k món ăn = 20k; 50k phụ thu giữ nguyên => Tổng 230k
        expect(breakdown.manualDiscountAmount, 20000);
        expect(breakdown.totalDiscountAmount, 20000);
        expect(breakdown.foodNet, 180000);
        expect(breakdown.totalAmount, 230000);
        // Điểm thưởng tính trên foodNet (180k / 100k = 1 điểm), không cộng trên 230k (= 2 điểm)
        expect(breakdown.estimatedEarnedPoints, 1);
      },
    );

    test(
      'Scenario 2: Tách món đang nấu sang bàn mới bảo toàn ItemStatus, CookingStartedAt và SplitFromItemId',
      () {
        final cookingStart = DateTime.utc(2026, 12, 8, 5, 30, 0);
        final cookingItem = OrderItem(
          orderItemId: 88,
          itemId: 15,
          itemName: 'Gà nướng mật ong',
          quantity: 2,
          unitPrice: 120000,
          lineTotal: 240000,
          note: 'Ít cay [COOKING] [URGE]',
          addedAt: DateTime.utc(2026, 12, 8, 5, 25, 0),
          itemStatus: 1,
          cookingStartedAt: cookingStart,
          isUrged: true,
        );

        expect(cookingItem.effectiveItemStatus, 1);
        expect(cookingItem.isCooking, isTrue);

        final payload = TableOperationsService.buildSplitItemPayload(
          cookingItem,
          targetOrderId: 900,
          moveQty: 1,
        );

        expect(payload['OrderId'], 900);
        expect(payload['Quantity'], 1);
        expect(payload['SplitFromItemId'], 88);
        expect(payload['ItemStatus'], 1);
        expect(
          payload['CookingStartedAt'],
          TimeUtils.toUtcIso(cookingStart),
        );
        expect(payload['Note'], contains('[COOKING]'));
      },
    );

    test(
      'Scenario 3: Phụ thu hư hại tài sản được loại khỏi SLA KDS và in tách mục riêng trên hóa đơn nhiệt',
      () {
        final oldTime = DateTime.now().subtract(const Duration(minutes: 45));
        final damageOrderItem = OrderItem(
          orderItemId: 90,
          itemId: 99,
          itemName: AssetDamageService.systemDamageItemName,
          quantity: 1,
          unitPrice: 75000,
          lineTotal: 75000,
          note: 'Vỡ dĩa sứ trắng [DAMAGE_FEE] [DONE]',
          addedAt: oldTime,
          isDamageFee: true,
          itemStatus: 3,
        );

        expect(damageOrderItem.isDamageFee, isTrue);
        expect(
          SlowDishService.evaluateItemSla(damageOrderItem).status,
          DishSlaStatus.completed,
        );

        final invoice = Invoice(
          invoiceId: 1,
          invoiceNo: 'HD20261208001',
          tableName: 'Bàn VIP 1',
          subtotal: 275000,
          discountAmount: 20000,
          discountPercent: 10,
          vatAmount: 0,
          vatPercent: 0,
          totalAmount: 255000,
          paymentMethod: 0,
          paidAt: DateTime.now(),
          items: [
            InvoiceItem(
              invoiceItemId: 1,
              itemId: 10,
              itemName: 'Lẩu Thái Hải Sản',
              quantity: 1,
              unitPrice: 200000,
              lineTotal: 200000,
            ),
            InvoiceItem(
              invoiceItemId: 2,
              itemId: 99,
              itemName: AssetDamageService.systemDamageItemName,
              quantity: 1,
              unitPrice: 75000,
              lineTotal: 75000,
              note: 'Vỡ dĩa sứ trắng [DAMAGE_FEE]',
            ),
          ],
        );

        final thermal = ReceiptFormatter.fromInvoice(invoice);
        expect(thermal, contains('Lẩu Thái Hải Sản'));
        expect(thermal, contains('Phu thu hu hai / do vo:'));
        expect(thermal, contains('Vỡ dĩa sứ trắng'));
      },
    );

    test(
      'Scenario 4: Giảm giá bồi hoàn SLA đã duyệt (15%) + Voucher (10%) chỉ gửi 10% lên AI, không báo động nhầm',
      () async {
        final manualOnlyForAi = InvoiceService.computeManualDiscountForAi(
          voucherOrCampaignPercent: 10.0,
          slaCompPercent: 15.0,
          hasApprovedSlaRecovery: true,
        );
        expect(manualOnlyForAi, 10.0);
        expect(manualOnlyForAi, lessThan(25.0));

        // Nếu SLA chưa được Quản lý phê duyệt -> AI vẫn tính đầy đủ để giám sát
        final unapprovedAiDiscount = InvoiceService.computeManualDiscountForAi(
          voucherOrCampaignPercent: 0.0,
          slaCompPercent: 30.0,
          hasApprovedSlaRecovery: false,
        );
        expect(unapprovedAiDiscount, 30.0);

        // Nhân viên không có approvedByManagerId không được phép tự áp giảm giá SLA
        final staffAttempt =
            await SlowDishService().applyServiceRecoveryDiscount(
          orderId: 1,
          discountPercent: 5.0,
          reason: 'Khách đợi lâu',
          accountId: 5,
          userRole: 1,
        );
        expect(staffAttempt.isSuccess, isFalse);
        expect(staffAttempt.error, contains('Quản lý'));
      },
    );

    test(
      'Scenario 5: Tag [KDS_OOS] bếp báo hết món được cleanDisplayNote làm sạch và không làm tăng điểm hủy của Phục vụ',
      () {
        const rawNote = 'Không hành Hết món: Hết thịt bò [KDS_OOS]';
        expect(AiTracker.isKdsOutOfStockItem(rawNote), isTrue);
        expect(
          AiTracker.cleanDisplayNote(rawNote),
          'Không hành Hết món: Hết thịt bò',
        );

        // Giả lập đơn chỉ do Bếp báo hết món, Phục vụ không tự xóa món
        final tracker = AiTracker()..startOrder();
        tracker.onItemAdded(3);
        tracker.onOrderConfirmed();

        expect(tracker.voidCount, 0);
        expect(tracker.itemsRemovedAfterConfirm, 0);
        expect(tracker.addRemoveRatio, 0.0);
      },
    );

    test(
      'Scenario 6: Đồng hồ KDS chuẩn UTC bắt đầu từ 00:00 khi mở bàn mới (không nhảy +07:00 hoặc số giả)',
      () {
        final nowUtc = DateTime.utc(2026, 12, 8, 12, 0, 0);
        final parsedFromNaiveUtc = TimeUtils.parseServerToLocal(
          '2026-12-08T12:00:00',
        );
        expect(
          KdsScreen.formatElapsedTimer(parsedFromNaiveUtc, now: nowUtc),
          '00:00',
        );

        final parsedFromZ = TimeUtils.parseServerToLocal(
          '2026-12-08T11:55:15Z',
        );
        expect(
          KdsScreen.formatElapsedTimer(parsedFromZ, now: nowUtc),
          '04:45',
        );

        final overHour = DateTime.utc(2026, 12, 8, 10, 45, 0);
        expect(
          KdsScreen.formatElapsedTimer(overHour, now: nowUtc),
          '1h 15p',
        );
      },
    );

    test(
      'FIX-02: computeCancelRate loại bỏ đơn đã gộp qua MergedIntoOrderId và tag [MERGED_INTO:...]',
      () {
        final orders = <Map<String, dynamic>>[
          // 1 đơn hợp lệ đã thanh toán
          {'Status': 1, 'Note': '', 'MergedIntoOrderId': null},
          // 1 đơn hủy thật sự
          {'Status': 2, 'Note': 'Khách bỏ về', 'MergedIntoOrderId': null},
          // Đơn đóng (Status = 2) do gộp bàn qua RPC (có cột MergedIntoOrderId) -> KHÔNG được tính là hủy
          {'Status': 2, 'Note': '', 'MergedIntoOrderId': 10},
          // Đơn đóng (Status = 2) do gộp bàn kiểu tag Note -> KHÔNG được tính là hủy
          {
            'Status': 2,
            'Note': '[MERGED_INTO:10]',
            'MergedIntoOrderId': null,
          },
        ];

        // Chỉ còn 2 đơn thực sự (1 paid, 1 cancelled) -> cancel_rate = 0.5 thay vì 3/4 = 0.75
        expect(InvoiceService.computeCancelRate(orders), 0.5);

        // Nếu toàn bộ đều là đơn gộp -> 0.0
        expect(
          InvoiceService.computeCancelRate([
            {'Status': 2, 'Note': '', 'MergedIntoOrderId': 99},
            {'Status': 2, 'Note': '[MERGED_INTO:99]', 'MergedIntoOrderId': null},
          ]),
          0.0,
        );
      },
    );

    test(
      'RLS Session Token: isSignedAppSessionToken chấp nhận token HMAC chuẩn và từ chối token legacy/giả mạo',
      () {
        const validToken =
            '12.1893456000.0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
        expect(AuthService.isSignedAppSessionToken(validToken), isTrue);
        expect(AuthService.isSignedAppSessionToken('supabase-session-1'), isFalse);
        expect(AuthService.isSignedAppSessionToken('12.1893456000.short'), isFalse);
        expect(AuthService.isSignedAppSessionToken(''), isFalse);
        expect(AuthService.isSignedAppSessionToken(null), isFalse);
      },
    );
  });
}
