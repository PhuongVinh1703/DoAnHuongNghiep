import 'package:flutter_test/flutter_test.dart';
import 'package:doanquanlyquananai_mobileapp/services/dashboard_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/alert_service.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';

void main() {
  group('Dashboard date boundary & UTC-to-local normalization', () {
    test('expands midnight end date to 23:59:59.999 local before UTC conversion', () {
      final startRaw = DateTime(2026, 12, 1).toIso8601String();
      final endRaw = DateTime(2026, 12, 1).toIso8601String();

      final fromUtc = DateTime.parse(
        DashboardService.normalizeDateBound(startRaw, isEnd: false)!,
      );
      final toUtc = DateTime.parse(
        DashboardService.normalizeDateBound(endRaw, isEnd: true)!,
      );

      // Khoảng thời gian của 1 ngày phải kéo dài trọn vẹn gần 24h thay vì 0ms
      expect(toUtc.difference(fromUtc).inHours, 23);
      expect(toUtc.difference(fromUtc).inMinutes, 23 * 60 + 59);
    });

    test('parses server UTC timestamp without Z suffix into local DateTime', () {
      final parsedLocal = DashboardService.parseServerUtcToLocal(
        '2026-12-03T03:18:25.065146',
      );
      final expectedLocal = DateTime.utc(2026, 12, 3, 3, 18, 25, 65, 146).toLocal();
      expect(parsedLocal.year, expectedLocal.year);
      expect(parsedLocal.month, expectedLocal.month);
      expect(parsedLocal.day, expectedLocal.day);
      expect(parsedLocal.hour, expectedLocal.hour);
    });
  });

  group('AlertService class mapping for AlertType = 1', () {
    test('does not misclassify unknown AlertType = 1 as SpeedAnomaly', () {
      final cls = AlertService.mapAlertTypeToClassName(
        1,
        features: {
          'session_duration': 900.0,
          'discount_percent': 0.0,
          'transaction_hour': 12,
          'void_count': 0,
          'cancel_rate': 0.0,
          'add_remove_ratio': 0.1,
          'items_removed_after_confirm': 0,
        },
      );
      expect(cls, 'GeneralAnomaly');
    });

    test('uses savedAnomalyType or matching rule features when AlertType = 1', () {
      expect(
        AlertService.mapAlertTypeToClassName(
          1,
          savedAnomalyType: 'AddRemoveAnomaly',
        ),
        'AddRemoveAnomaly',
      );
      expect(
        AlertService.mapAlertTypeToClassName(
          1,
          features: {'discount_percent': 30.0, 'session_duration': 500.0},
        ),
        'ExcessiveDiscount',
      );
    });
  });

  group('AiTracker note preservation across KDS and Waiter updates', () {
    test('preserves [KDS_READY] when waiter requests bill and vice versa', () {
      final kdsMarked = AiTracker.buildUpdatedNote(
        currentNote: 'Ít cay [CUS_PHONE:0909123456]',
        kitchenReady: true,
      );
      expect(AiTracker.isKitchenReady(kdsMarked), isTrue);

      final waiterBill = AiTracker.buildUpdatedNote(
        currentNote: kdsMarked,
        requestPayment: true,
        tracker: AiTracker.fromRaw(voidCount: 1, totalAdded: 3),
      );
      expect(AiTracker.isKitchenReady(waiterBill), isTrue);
      expect(AiTracker.isPaymentRequested(waiterBill), isTrue);
      expect(AiTracker.extractCustomerPhone(waiterBill), '0909123456');
      expect(AiTracker.cleanDisplayNote(waiterBill), 'Ít cay');
    });
  });
}
