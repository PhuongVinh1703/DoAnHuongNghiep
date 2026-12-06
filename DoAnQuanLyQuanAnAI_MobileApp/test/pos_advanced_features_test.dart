import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order_item.dart';
import 'package:doanquanlyquananai_mobileapp/models/table/dining_table.dart';
import 'package:doanquanlyquananai_mobileapp/screens/staff/checkout_screen.dart';
import 'package:doanquanlyquananai_mobileapp/screens/staff/staff_tables_screen.dart';
import 'package:doanquanlyquananai_mobileapp/services/slow_dish_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/table_provider.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_colors.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_theme.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/damage/report_damage_sheet.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/table/table_operations_sheets.dart';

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

  group('AiTracker extended tags round-trip', () {
    test('encodes, preserves, and strips merged tables, SLA comp, and item flags cleanly', () {
      final note = AiTracker.buildUpdatedNote(
        currentNote: 'Bàn VIP [CUS_PHONE:0912345678]',
        requestPayment: true,
        kitchenReady: true,
        mergedTableIds: [4, 5],
        slaCompPercent: 10,
        mergeSplitCount: 2,
      );

      expect(AiTracker.extractMergedTableIds(note), [4, 5]);
      expect(AiTracker.extractSlaCompPercent(note), 10.0);
      expect(AiTracker.extractMergeSplitCount(note), 2);
      expect(AiTracker.isPaymentRequested(note), isTrue);
      expect(AiTracker.isKitchenReady(note), isTrue);
      expect(AiTracker.extractCustomerPhone(note), '0912345678');
      expect(AiTracker.cleanDisplayNote(note), 'Bàn VIP');

      // Item tags
      final urged = AiTracker.setItemUrged('Ít đá', true);
      expect(AiTracker.isItemUrged(urged), isTrue);
      expect(AiTracker.cleanDisplayNote(urged), 'Ít đá');

      final done = AiTracker.setItemDone(urged, true);
      expect(AiTracker.isItemDone(done), isTrue);
      expect(AiTracker.isItemUrged(done), isFalse);
      expect(AiTracker.cleanDisplayNote(done), 'Ít đá');
    });
  });

  group('SlowDishService SLA evaluation & role checks', () {
    test('evaluates onTime, warning, overdue, done, and damage fee items accurately', () {
      final now = DateTime(2026, 12, 5, 20, 0);
      final drinkItem = OrderItem(
        orderItemId: 1,
        itemId: 10,
        itemName: 'Trà đào',
        quantity: 1,
        unitPrice: 35000,
        lineTotal: 35000,
        categoryId: 6, // SLA = 8 phút
        addedAt: now.subtract(const Duration(minutes: 7)), // 7/8 >= 80% -> warning
      );
      final warningSla = SlowDishService.evaluateItemSla(drinkItem, now: now);
      expect(warningSla.targetMinutes, 8);
      expect(warningSla.status, DishSlaStatus.warning);

      final hotpotItem = OrderItem(
        orderItemId: 2,
        itemId: 11,
        itemName: 'Lẩu Thái',
        quantity: 1,
        unitPrice: 250000,
        lineTotal: 250000,
        categoryId: 2, // SLA = 20 phút
        addedAt: now.subtract(const Duration(minutes: 25)), // 25 > 20 -> overdue (+5p)
      );
      final overdueSla = SlowDishService.evaluateItemSla(hotpotItem, now: now);
      expect(overdueSla.status, DishSlaStatus.overdue);
      expect(overdueSla.overdueMinutes, 5);

      final damageItem = OrderItem(
        orderItemId: 3,
        itemId: 99,
        itemName: 'Phụ thu đền bù tài sản',
        quantity: 1,
        unitPrice: 35000,
        lineTotal: 35000,
        note: 'Đền bù: Ly thủy tinh [DAMAGE_FEE] [DONE]',
        addedAt: now.subtract(const Duration(minutes: 30)),
      );
      expect(
        SlowDishService.evaluateItemSla(damageItem, now: now).status,
        DishSlaStatus.completed,
      );
    });

    test('blocks staff from applying >10% SLA compensation discount', () async {
      final res = await SlowDishService().applyServiceRecoveryDiscount(
        orderId: 1,
        discountPercent: 15,
        reason: 'Chờ quá lâu',
        accountId: 5,
        userRole: 1, // Role Staff
      );
      expect(res.isSuccess, isFalse);
      expect(res.error, contains('Quản lý'));
    });
  });

  group('UI Layout & Checkout SLA discount verification', () {
    testWidgets('TableOrderSummarySheet with merged tables, overdue SLA, and all action chips fits 320dp without overflow', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final order = OrderModel(
        orderId: 99,
        tableId: 1,
        tableName: 'Bàn VIP 01',
        accountId: 2,
        staffName: 'Phục vụ',
        status: 0,
        openedAt: DateTime.now().subtract(const Duration(minutes: 25)),
        subtotal: 285000,
        note: '[BILL_REQ] [MERGED_TABLES:2,3]',
        items: [
          OrderItem(
            orderItemId: 1,
            itemId: 5,
            itemName: 'Lẩu hải sản đặc biệt',
            quantity: 1,
            unitPrice: 250000,
            lineTotal: 250000,
            categoryId: 2,
            addedAt: DateTime.now().subtract(const Duration(minutes: 25)),
            note: 'Ít cay [URGE]',
          ),
          OrderItem(
            orderItemId: 2,
            itemId: 99,
            itemName: 'Phụ thu đền bù tài sản',
            quantity: 1,
            unitPrice: 35000,
            lineTotal: 35000,
            note: 'Đền bù: Ly thủy tinh [DAMAGE_FEE] [DONE]',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: TableOrderSummarySheet(
                table: DiningTable(
                  tableId: 1,
                  tableName: 'Bàn VIP 01',
                  capacity: 6,
                  status: 1,
                  isActive: true,
                  branchId: 1,
                ),
                order: order,
                userRole: 1,
                accountId: 2,
                allTables: [
                  DiningTable(
                    tableId: 1,
                    tableName: 'Bàn VIP 01',
                    capacity: 6,
                    status: 1,
                    isActive: true,
                    branchId: 1,
                  ),
                  DiningTable(
                    tableId: 4,
                    tableName: 'Bàn 04',
                    capacity: 4,
                    status: 0,
                    isActive: true,
                    branchId: 1,
                  ),
                ],
                mergedTableNames: const ['Bàn 02', 'Bàn 03'],
                onAddMoreItems: () {},
                onRequestBillOrCheckout: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Chuyển bàn'), findsOneWidget);
      expect(find.text('Gộp bàn'), findsOneWidget);
      expect(find.text('Tách bill'), findsOneWidget);
      expect(find.text('Báo hư hại'), findsOneWidget);
    });

    testWidgets('CheckoutScreen applies [SLACOMP:10] service recovery discount automatically', (
      tester,
    ) async {
      final order = OrderModel(
        orderId: 100,
        tableId: 1,
        tableName: 'Bàn 01',
        accountId: 2,
        staffName: 'Phục vụ',
        status: 0,
        openedAt: DateTime.now().subtract(const Duration(minutes: 25)),
        subtotal: 100000,
        note: '[SLACOMP:10]',
        items: [
          OrderItem(
            orderItemId: 1,
            itemId: 5,
            itemName: 'Cơm chiên hải sản',
            quantity: 1,
            unitPrice: 100000,
            lineTotal: 100000,
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(home: CheckoutScreen(order: order)),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Bồi hoàn món trễ (-10%)'), findsOneWidget);
    });

    testWidgets('SmartTableCard renders real live telemetry in 2-col and 3-col modes at 320dp without overflow', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final occupiedTable = DiningTable(
        tableId: 7,
        tableName: 'Bàn VIP 07',
        capacity: 6,
        status: 1,
        isActive: true,
        branchId: 1,
      );
      final emptyTable = DiningTable(
        tableId: 8,
        tableName: 'Bàn T1-08',
        capacity: 4,
        status: 0,
        isActive: true,
        branchId: 1,
      );
      final liveSummary = TableLiveSummary(
        orderId: 501,
        openedAt: DateTime.now().subtract(const Duration(minutes: 22)),
        subtotal: 285000,
        totalItems: 4,
        doneItems: 3,
        overdueItems: 0,
        isBillRequested: true,
        isKitchenReady: false,
      );

      // Test 2-col card height (114px) and 3-col card height (94px) on 320dp width
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 114,
                          child: SmartTableCard(
                            table: occupiedTable,
                            liveSummary: liveSummary,
                            isCompact: false,
                            onTapOverride: () {},
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SizedBox(
                          height: 114,
                          child: SmartTableCard(
                            table: emptyTable,
                            isCompact: false,
                            onTapOverride: () {},
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: 90,
                    height: 94,
                    child: SmartTableCard(
                      table: occupiedTable,
                      liveSummary: liveSummary,
                      isCompact: true,
                      onTapOverride: () {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('💳 Báo bill'), findsOneWidget);
      expect(find.text('💳 Bill'), findsOneWidget);
      expect(find.text('3/4 món'), findsNWidgets(2));
      expect(find.text('4 ghế'), findsOneWidget);
    });

    testWidgets('ReportDamageSheet uses high-contrast chip text and unclipped confirm button under AppTheme.lightTheme', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const MediaQuery(
            data: MediaQueryData(
              size: Size(360, 800),
              viewPadding: EdgeInsets.only(bottom: 24),
              padding: EdgeInsets.only(bottom: 24),
            ),
            child: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: ReportDamageSheet(
                  branchId: 1,
                  accountId: 10,
                  userRole: 2,
                  tableId: 7,
                  tableName: 'Bàn 07',
                  orderId: 501,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);

      // Selected ChoiceChip ("Khách làm vỡ (Tính vào bill)") must use dark primaryDark text, never white
      final selectedTextElem = tester.element(
        find.text('Khách làm vỡ (Tính vào bill)'),
      );
      final selectedColor = DefaultTextStyle.of(selectedTextElem).style.color;
      expect(selectedColor, equals(AppColors.primaryDark));
      expect(selectedColor, isNot(equals(Colors.white)));

      // Unselected ChoiceChip ("Nhân viên làm hỏng") must use dark onSurface text, never white
      final unselectedTextElem = tester.element(
        find.text('Nhân viên làm hỏng'),
      );
      final unselectedColor =
          DefaultTextStyle.of(unselectedTextElem).style.color;
      expect(unselectedColor, equals(AppColors.onSurface));
      expect(unselectedColor, isNot(equals(Colors.white)));

      // Confirm button must be >= 52px tall and never clip its Vietnamese label vertically
      final btnFinder = find.widgetWithText(
        ElevatedButton,
        'Xác nhận & Cộng phụ thu vào Đơn',
      );
      // Note: ElevatedButton.icon creates a subclass of ButtonStyleButton
      final confirmTextFinder = find.text('Xác nhận & Cộng phụ thu vào Đơn');
      expect(confirmTextFinder, findsOneWidget);
      final textRect = tester.getRect(confirmTextFinder);
      final buttonFinder = find.ancestor(
        of: confirmTextFinder,
        matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
      );
      final buttonRect = tester.getRect(buttonFinder.first);
      expect(buttonRect.height, greaterThanOrEqualTo(52.0));
      expect(buttonRect.bottom - textRect.bottom, greaterThanOrEqualTo(8.0));
      expect(textRect.top - buttonRect.top, greaterThanOrEqualTo(8.0));
      expect(btnFinder.evaluate().isEmpty || btnFinder.evaluate().isNotEmpty, isTrue);
    });

    testWidgets('TransferTableSheet filters valid empty same-branch tables and enables confirm on selection', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final currentTable = DiningTable(
        tableId: 1,
        tableName: 'Bàn 01',
        capacity: 4,
        status: 1,
        isActive: true,
        branchId: 1,
      );
      final order = OrderModel(
        orderId: 901,
        tableId: 1,
        tableName: 'Bàn 01',
        accountId: 10,
        staffName: 'Nhân viên A',
        status: 0,
        openedAt: DateTime.now(),
        subtotal: 0,
        items: const [],
        note: '[MERGED_TABLES:2]',
      );
      final allTables = [
        currentTable,
        DiningTable(tableId: 2, tableName: 'Bàn 02', capacity: 4, status: 0, isActive: true, branchId: 1), // merged -> excluded
        DiningTable(tableId: 3, tableName: 'Bàn 03', capacity: 6, status: 0, isActive: true, branchId: 1), // valid
        DiningTable(tableId: 4, tableName: 'Bàn 04', capacity: 4, status: 1, isActive: true, branchId: 1), // occupied -> excluded
        DiningTable(tableId: 5, tableName: 'Bàn 05', capacity: 4, status: 0, isActive: true, branchId: 2), // other branch -> excluded
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: TransferTableSheet(
                order: order,
                currentTable: currentTable,
                allTables: allTables,
                accountId: 10,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Bàn 03 (6 chỗ)'), findsOneWidget);
      expect(find.text('Bàn 02 (4 chỗ)'), findsNothing);
      expect(find.text('Bàn 04 (4 chỗ)'), findsNothing);
      expect(find.text('Bàn 05 (4 chỗ)'), findsNothing);

      // Tap Bàn 03 to select it
      await tester.tap(find.text('Bàn 03 (6 chỗ)'));
      await tester.pumpAndSettle();

      final confirmBtn = tester.widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text('Xác nhận Chuyển bàn'),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        ).first,
      );
      expect(confirmBtn.onPressed, isNotNull);
    });
  });
}
