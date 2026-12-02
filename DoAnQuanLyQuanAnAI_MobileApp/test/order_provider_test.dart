import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:doanquanlyquananai_mobileapp/core/network/api_response.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/services/order_provider.dart';

void main() {
  test(
    'an older table response cannot replace the most recently selected table',
    () async {
      final firstTableResponse = Completer<ApiResult<OrderModel?>>();
      final provider = OrderProvider(
        fetchOpenOrder: (tableId) {
          if (tableId == 20) return firstTableResponse.future;
          return Future.value(
            ApiResult<OrderModel?>.success(
              OrderModel(
                orderId: 2,
                tableId: 21,
                tableName: 'Bàn 21',
                accountId: 7,
                staffName: 'Phục vụ',
                status: 0,
                openedAt: DateTime(2025),
                subtotal: 0,
                items: const [],
              ),
            ),
          );
        },
      );

      final firstRequest = provider.fetchOpenOrderForTable(20);
      expect(await provider.fetchOpenOrderForTable(21), isTrue);
      firstTableResponse.complete(
        ApiResult<OrderModel?>.success(
          OrderModel(
            orderId: 1,
            tableId: 20,
            tableName: 'Bàn 20',
            accountId: 7,
            staffName: 'Phục vụ',
            status: 0,
            openedAt: DateTime(2025),
            subtotal: 0,
            items: const [],
          ),
        ),
      );

      expect(await firstRequest, isFalse);
      expect(provider.currentOrder?.tableId, 21);
      expect(provider.isLoading, isFalse);
    },
  );

  test(
    'failed table fetch never leaves the previously selected table order active',
    () async {
      final provider = OrderProvider(
        fetchOpenOrder: (tableId) async =>
            ApiResult<OrderModel?>.failure('network unavailable'),
      );
      provider.setCurrentOrder(
        OrderModel(
          orderId: 1,
          tableId: 20,
          tableName: 'Bàn 20',
          accountId: 7,
          staffName: 'Phục vụ',
          status: 0,
          openedAt: DateTime(2025),
          subtotal: 0,
          items: const [],
        ),
      );

      await provider.fetchOpenOrderForTable(20);

      expect(provider.currentOrder, isNull);
      expect(provider.error, 'network unavailable');
      expect(provider.isLoading, isFalse);
    },
  );
}
