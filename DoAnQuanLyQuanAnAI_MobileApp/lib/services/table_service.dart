import 'package:doanquanlyquananai_mobileapp/core/network/api_response.dart';
import 'package:doanquanlyquananai_mobileapp/models/table/dining_table.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class TableService {
  final _db = Supabase.instance.client;

  Future<ApiResult<List<DiningTable>>> getTables({
    int? branchId,
    int? status,
    bool includeInactive = false,
  }) async {
    try {
      var query = _db.from('DiningTables').select();
      if (!includeInactive) {
        query = query.eq('IsActive', true);
      }
      if (branchId != null) {
        query = query.eq('BranchId', branchId);
      }
      if (status != null) {
        query = query.eq('Status', status);
      }
      final res = await query.order('TableId');
      final list = (res as List).map((e) => DiningTable.fromJson(e)).toList();
      return ApiResult.success(list);
    } catch (e) {
      return ApiResult.failure('Không thể tải danh sách bàn: $e');
    }
  }

  Future<ApiResult<DiningTable>> getTableById(int id) async {
    try {
      final res = await _db
          .from('DiningTables')
          .select()
          .eq('TableId', id)
          .single();
      return ApiResult.success(DiningTable.fromJson(res));
    } catch (e) {
      return ApiResult.failure('Không tìm thấy bàn: $e');
    }
  }

  Future<ApiResult<void>> updateStatus(int tableId, int status) async {
    try {
      await _db
          .from('DiningTables')
          .update({'Status': status})
          .eq('TableId', tableId);
      return ApiResult.success(null);
    } catch (e) {
      return ApiResult.failure('Không thể cập nhật trạng thái bàn: $e');
    }
  }

  Future<ApiResult<DiningTable>> createTable({
    required String tableName,
    int capacity = 4,
    required int branchId,
  }) async {
    try {
      final res = await _db.from('DiningTables').insert({
        'TableName': tableName.trim(),
        'Capacity':  capacity,
        'BranchId':  branchId,
        'Status':    0,
        'IsActive':  true,
      }).select().single();
      return ApiResult.success(DiningTable.fromJson(res));
    } catch (e) {
      return ApiResult.failure('Không thể tạo bàn: $e');
    }
  }

  Future<ApiResult<DiningTable>> updateTable({
    required int tableId,
    required String tableName,
  }) async {
    try {
      final res = await _db
          .from('DiningTables')
          .update({'TableName': tableName.trim()})
          .eq('TableId', tableId)
          .select()
          .single();
      return ApiResult.success(DiningTable.fromJson(res));
    } catch (e) {
      return ApiResult.failure('Không thể cập nhật bàn: $e');
    }
  }

  Future<ApiResult<bool>> toggleActive(int tableId) async {
    try {
      // Lấy trạng thái hiện tại rồi đảo ngược
      final current = await _db
          .from('DiningTables')
          .select('IsActive, Status')
          .eq('TableId', tableId)
          .single();
      final isActive = current['IsActive'] as bool? ?? true;
      final status = current['Status'] as int? ?? 0;

      if (isActive && status != 0) {
        return ApiResult.failure(
          'Bàn đang có khách hoặc đang giữ chỗ, không thể tạm ẩn.',
        );
      }

      if (isActive) {
        final openOrders = await _db
            .from('Orders')
            .select('OrderId')
            .eq('TableId', tableId)
            .eq('Status', 0)
            .limit(1);
        if ((openOrders as List).isNotEmpty) {
          return ApiResult.failure(
            'Bàn đang có đơn hàng mở, không thể tạm ẩn.',
          );
        }
      }

      final newActive = !isActive;
      await _db
          .from('DiningTables')
          .update({'IsActive': newActive})
          .eq('TableId', tableId);
      return ApiResult.success(newActive);
    } catch (e) {
      return ApiResult.failure('Không thể thay đổi trạng thái bàn: $e');
    }
  }

  Future<ApiResult<void>> deleteTable(int tableId) async {
    try {
      final current = await _db
          .from('DiningTables')
          .select('Status')
          .eq('TableId', tableId)
          .single();
      final status = current['Status'] as int? ?? 0;
      if (status != 0) {
        return ApiResult.failure(
          'Không thể xóa bàn đang có khách hoặc đang giữ chỗ.',
        );
      }

      final openOrders = await _db
          .from('Orders')
          .select('OrderId')
          .eq('TableId', tableId)
          .eq('Status', 0)
          .limit(1);
      if ((openOrders as List).isNotEmpty) {
        return ApiResult.failure('Bàn đang có đơn hàng mở, không thể xóa.');
      }

      final anyOrders = await _db
          .from('Orders')
          .select('OrderId')
          .eq('TableId', tableId)
          .limit(1);
      if ((anyOrders as List).isNotEmpty) {
        return ApiResult.failure(
          'HAS_HISTORY:Bàn đã có lịch sử đơn hàng. Bạn có thể Tạm ẩn bàn thay vì xóa vĩnh viễn.',
        );
      }

      final anyInvoices = await _db
          .from('Invoices')
          .select('InvoiceId')
          .eq('TableId', tableId)
          .limit(1);
      if ((anyInvoices as List).isNotEmpty) {
        return ApiResult.failure(
          'HAS_HISTORY:Bàn đã có lịch sử hóa đơn. Bạn có thể Tạm ẩn bàn thay vì xóa vĩnh viễn.',
        );
      }

      await _db.from('DiningTables').delete().eq('TableId', tableId);
      return ApiResult.success(null);
    } catch (e) {
      return ApiResult.failure('Không thể xóa bàn: $e');
    }
  }
}
