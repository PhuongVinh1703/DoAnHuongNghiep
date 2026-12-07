// ignore_for_file: avoid_print
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:doanquanlyquananai_mobileapp/config/app_config.dart';
import 'package:doanquanlyquananai_mobileapp/services/branch_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/menu_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/table_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/customer_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/discount_service.dart';
import 'package:doanquanlyquananai_mobileapp/core/storage/local_cache.dart';
import 'package:doanquanlyquananai_mobileapp/services/invoice_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/order_service.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';

const bool _runLiveWriteTests = bool.fromEnvironment(
  'RUN_LIVE_WRITE_TESTS',
  defaultValue: false,
);
const String _skipLiveWriteReason =
    'Chỉ chạy khi truyền --dart-define=RUN_LIVE_WRITE_TESTS=true để tránh ghi dữ liệu rác lên DB thật';

Future<({int tableId, int accountId, int itemId})?> _resolveLiveWriteFixtures() async {
  final db = Supabase.instance.client;
  final tableRows = await db
      .from('DiningTables')
      .select('TableId')
      .eq('Status', 0)
      .eq('IsActive', true)
      .limit(1);
  final accRows = await db
      .from('Accounts')
      .select('AccountId')
      .eq('IsActive', true)
      .limit(1);
  final itemRows = await db
      .from('MenuItems')
      .select('ItemId')
      .eq('IsAvailable', true)
      .limit(1);

  if ((tableRows as List).isEmpty ||
      (accRows as List).isEmpty ||
      (itemRows as List).isEmpty) {
    return null;
  }
  return (
    tableId: (tableRows.first['TableId'] as num).toInt(),
    accountId: (accRows.first['AccountId'] as num).toInt(),
    itemId: (itemRows.first['ItemId'] as num).toInt(),
  );
}

void main() {
  HttpOverrides.global = null; // Allow real network requests in flutter test

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null; // Override mock HTTP client after binding initialization
    // Setup SharedPreferences mock initial values
    SharedPreferences.setMockInitialValues({});
    await LocalCache.init();
    try {
      await Supabase.initialize(
        url: AppConfig.supabaseUrl,
        anonKey: AppConfig.supabaseAnonKey,
      );
    } catch (_) {}
  });

  group('Supabase Service Integration Tests', () {
    test('BranchService - getBranches', () async {
      final service = BranchService();
      final result = await service.getBranches();
      if (!result.isSuccess) {
        print('BranchService error: ${result.error}');
      }
      expect(result.isSuccess, true);
      expect(result.data, isNotNull);
      print('✓ Loaded ${result.data!.length} branches successfully.');
    });

    test('MenuService - getActiveCategories', () async {
      final service = MenuService();
      final result = await service.getActiveCategories();
      if (!result.isSuccess) {
        print('getActiveCategories error: ${result.error}');
      }
      expect(result.isSuccess, true);
      expect(result.data, isNotNull);
      print('✓ Loaded ${result.data!.length} menu categories successfully.');
    });

    test('MenuService - getAvailableItems', () async {
      final service = MenuService();
      final result = await service.getAvailableItems();
      if (!result.isSuccess) {
        print('getAvailableItems error: ${result.error}');
      }
      expect(result.isSuccess, true);
      expect(result.data, isNotNull);
      print('✓ Loaded ${result.data!.length} menu items successfully.');
    });

    test('TableService - getTables', () async {
      final service = TableService();
      final result = await service.getTables();
      if (!result.isSuccess) {
        print('getTables error: ${result.error}');
      }
      expect(result.isSuccess, true);
      expect(result.data, isNotNull);
      print('✓ Loaded ${result.data!.length} dining tables successfully.');
    });

    test('CustomerService - searchCustomers', () async {
      final service = CustomerService();
      final result = await service.searchCustomers();
      if (!result.isSuccess) {
        print('searchCustomers error: ${result.error}');
      }
      expect(result.isSuccess, true);
      expect(result.data, isNotNull);
      print('✓ CustomerService searchCustomers runs and loads data successfully.');
    });

    test('DiscountService - getCampaigns and validateCampaign', () async {
      final service = DiscountService();
      final result = await service.getCampaigns();
      if (!result.isSuccess) {
        print('getCampaigns error: ${result.error}');
      }
      expect(result.isSuccess, true);
      expect(result.data, isNotNull);
      print('✓ Loaded ${result.data!.length} discount campaigns successfully.');

      // Luôn kiểm tra mã không tồn tại phải bị từ chối rõ ràng
      final invalidRes = await service.validateCampaign('INVALID_TEST_CODE_999', 200000);
      expect(invalidRes.isSuccess, false);

      // Nếu DB đang có chiến dịch còn hiệu lực, kiểm tra validate chiến dịch đầu tiên
      final now = DateTime.now();
      final activeCampaigns = result.data!.where((c) {
        final withinDate = !now.isBefore(c.startDate) && !now.isAfter(c.endDate);
        final hasQuota = c.usageLimit <= 0 || c.usedCount < c.usageLimit;
        return c.isActive && withinDate && hasQuota;
      }).toList();

      if (activeCampaigns.isNotEmpty) {
        final firstActive = activeCampaigns.first;
        final valResult = await service.validateCampaign(
          firstActive.code,
          firstActive.minOrderValue + 10000,
        );
        expect(valResult.isSuccess, true);
        expect(valResult.data, isNotNull);
        expect(valResult.data!.code, firstActive.code);
        print(
          '✓ Validated active campaign ${firstActive.code}: Giảm ${valResult.data!.discountValue}%',
        );
      } else {
        print('ℹ Hiện không có campaign active trên DB, đã xác minh từ chối mã không hợp lệ.');
      }
    });

    test('InvoiceService - checkout and AI prediction (SpeedAnomaly)', () async {
      final fixtures = await _resolveLiveWriteFixtures();
      expect(fixtures, isNotNull, reason: 'Không tìm thấy bàn/tài khoản/món hợp lệ trên DB');
      final f = fixtures!;

      final orderService = OrderService();
      final invoiceService = InvoiceService();

      final orderResult = await orderService.createOrder(
        tableId: f.tableId,
        accountId: f.accountId,
      );
      expect(orderResult.isSuccess, true);
      final order = orderResult.data!;

      final addResult = await orderService.addItem(order.orderId, f.itemId, 1);
      expect(addResult.isSuccess, true);

      final tracker = AiTracker.fromRaw(
        startTime: DateTime.now().subtract(const Duration(seconds: 15)),
        voidCount: 0,
        totalAdded: 1,
        totalRemoved: 0,
        removedAfterConfirm: 0,
        hasConfirmed: true,
      );

      final checkoutResult = await invoiceService.checkout(
        orderId: order.orderId,
        accountId: f.accountId,
        tableId: f.tableId,
        paymentMethod: 0,
        tracker: tracker,
      );

      expect(checkoutResult.isSuccess, true);
    }, skip: _runLiveWriteTests ? false : _skipLiveWriteReason);

    test('InvoiceService - checkout and AI prediction (ExcessiveDiscount)', () async {
      final fixtures = await _resolveLiveWriteFixtures();
      expect(fixtures, isNotNull, reason: 'Không tìm thấy bàn/tài khoản/món hợp lệ trên DB');
      final f = fixtures!;

      final orderService = OrderService();
      final invoiceService = InvoiceService();

      final orderResult = await orderService.createOrder(
        tableId: f.tableId,
        accountId: f.accountId,
      );
      expect(orderResult.isSuccess, true);
      final order = orderResult.data!;

      final addResult = await orderService.addItem(order.orderId, f.itemId, 1);
      expect(addResult.isSuccess, true);

      await Supabase.instance.client
          .from('Orders')
          .update({'OpenedAt': DateTime.now().toUtc().subtract(const Duration(seconds: 300)).toIso8601String()})
          .eq('OrderId', order.orderId);

      final tracker = AiTracker.fromRaw(
        startTime: DateTime.now().subtract(const Duration(seconds: 300)),
        voidCount: 0,
        totalAdded: 1,
        totalRemoved: 0,
        removedAfterConfirm: 0,
        hasConfirmed: true,
      );

      final checkoutResult = await invoiceService.checkout(
        orderId: order.orderId,
        accountId: f.accountId,
        tableId: f.tableId,
        paymentMethod: 0,
        tracker: tracker,
        appliedDiscountPercent: 30,
      );

      expect(checkoutResult.isSuccess, true);
    }, skip: _runLiveWriteTests ? false : _skipLiveWriteReason);

    test('InvoiceService - checkout and AI prediction (AddRemoveAnomaly)', () async {
      final fixtures = await _resolveLiveWriteFixtures();
      expect(fixtures, isNotNull, reason: 'Không tìm thấy bàn/tài khoản/món hợp lệ trên DB');
      final f = fixtures!;

      final orderService = OrderService();
      final invoiceService = InvoiceService();

      final orderResult = await orderService.createOrder(
        tableId: f.tableId,
        accountId: f.accountId,
      );
      expect(orderResult.isSuccess, true);
      final order = orderResult.data!;

      final addResult = await orderService.addItem(order.orderId, f.itemId, 1);
      expect(addResult.isSuccess, true);

      await Supabase.instance.client
          .from('Orders')
          .update({'OpenedAt': DateTime.now().toUtc().subtract(const Duration(seconds: 300)).toIso8601String()})
          .eq('OrderId', order.orderId);

      final tracker = AiTracker.fromRaw(
        startTime: DateTime.now().subtract(const Duration(seconds: 300)),
        voidCount: 4,
        totalAdded: 10,
        totalRemoved: 8,
        removedAfterConfirm: 8,
        hasConfirmed: true,
      );

      final checkoutResult = await invoiceService.checkout(
        orderId: order.orderId,
        accountId: f.accountId,
        tableId: f.tableId,
        paymentMethod: 0,
        tracker: tracker,
      );

      expect(checkoutResult.isSuccess, true);
    }, skip: _runLiveWriteTests ? false : _skipLiveWriteReason);

    test('InvoiceService - checkout and AI prediction (FrequentCancellation)', () async {
      final fixtures = await _resolveLiveWriteFixtures();
      expect(fixtures, isNotNull, reason: 'Không tìm thấy bàn/tài khoản/món hợp lệ trên DB');
      final f = fixtures!;

      final orderService = OrderService();
      final invoiceService = InvoiceService();

      final orderResult = await orderService.createOrder(
        tableId: f.tableId,
        accountId: f.accountId,
      );
      expect(orderResult.isSuccess, true);
      final order = orderResult.data!;

      final addResult = await orderService.addItem(order.orderId, f.itemId, 1);
      expect(addResult.isSuccess, true);

      await Supabase.instance.client
          .from('Orders')
          .update({'OpenedAt': DateTime.now().toUtc().subtract(const Duration(seconds: 300)).toIso8601String()})
          .eq('OrderId', order.orderId);

      final tracker = AiTracker.fromRaw(
        startTime: DateTime.now().subtract(const Duration(seconds: 300)),
        voidCount: 8,
        totalAdded: 5,
        totalRemoved: 0,
        removedAfterConfirm: 0,
        hasConfirmed: true,
        cancelRate: 0.60,
      );

      final checkoutResult = await invoiceService.checkout(
        orderId: order.orderId,
        accountId: f.accountId,
        tableId: f.tableId,
        paymentMethod: 0,
        tracker: tracker,
      );

      expect(checkoutResult.isSuccess, true);
    }, skip: _runLiveWriteTests ? false : _skipLiveWriteReason);
  });
}
