import 'package:doanquanlyquananai_mobileapp/core/network/api_response.dart';
import 'package:doanquanlyquananai_mobileapp/models/branch/branch.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class BranchService {
  final _db = Supabase.instance.client;

  Future<ApiResult<List<Branch>>> getBranches({bool includeInactive = false}) async {
    try {
      var query = _db.from('Branches').select();
      if (!includeInactive) {
        query = query.eq('IsActive', true);
      }
      final res = await query.order('BranchId');
      final list = (res as List).map((e) => Branch.fromJson(e)).toList();
      return ApiResult.success(list);
    } catch (e) {
      return ApiResult.failure('Không thể tải danh sách chi nhánh: $e');
    }
  }

  Future<ApiResult<Branch>> createBranch({
    required String name,
    String? address,
    String? phone,
  }) async {
    try {
      final cleanName = name.trim();
      final cleanAddress = address?.trim();
      final cleanPhone = phone?.trim();
      final res = await _db.from('Branches').insert({
        'Name': cleanName,
        'Address': (cleanAddress != null && cleanAddress.isNotEmpty) ? cleanAddress : null,
        'Phone': (cleanPhone != null && cleanPhone.isNotEmpty) ? cleanPhone : null,
        'IsActive': true,
      }).select().single();
      return ApiResult.success(Branch.fromJson(res));
    } catch (e) {
      return ApiResult.failure('Không thể tạo chi nhánh: $e');
    }
  }

  Future<ApiResult<Branch>> updateBranch({
    required int branchId,
    required String name,
    String? address,
    String? phone,
  }) async {
    try {
      final cleanName = name.trim();
      final cleanAddress = address?.trim();
      final cleanPhone = phone?.trim();
      final res = await _db
          .from('Branches')
          .update({
            'Name': cleanName,
            'Address': (cleanAddress != null && cleanAddress.isNotEmpty) ? cleanAddress : null,
            'Phone': (cleanPhone != null && cleanPhone.isNotEmpty) ? cleanPhone : null,
          })
          .eq('BranchId', branchId)
          .select()
          .single();
      return ApiResult.success(Branch.fromJson(res));
    } catch (e) {
      return ApiResult.failure('Không thể cập nhật chi nhánh: $e');
    }
  }

  Future<ApiResult<bool>> toggleActive(int branchId) async {
    try {
      final current = await _db
          .from('Branches')
          .select('IsActive')
          .eq('BranchId', branchId)
          .single();
      final isActive = current['IsActive'] as bool? ?? true;

      if (isActive) {
        final openOrders = await _db
            .from('Orders')
            .select('OrderId, DiningTables!inner(BranchId)')
            .eq('Status', 0)
            .eq('DiningTables.BranchId', branchId)
            .limit(1);
        if ((openOrders as List).isNotEmpty) {
          return ApiResult.failure(
            'Chi nhánh đang có đơn hàng chưa thanh toán, không thể tạm ngưng.',
          );
        }
      }

      final newActive = !isActive;
      await _db
          .from('Branches')
          .update({'IsActive': newActive})
          .eq('BranchId', branchId);
      return ApiResult.success(newActive);
    } catch (e) {
      return ApiResult.failure('Không thể thay đổi trạng thái chi nhánh: $e');
    }
  }

  Future<ApiResult<void>> deleteBranch(int branchId) async {
    try {
      final accounts = await _db
          .from('Accounts')
          .select('AccountId')
          .eq('BranchId', branchId)
          .limit(1);
      if ((accounts as List).isNotEmpty) {
        return ApiResult.failure(
          'HAS_HISTORY:Chi nhánh đang có tài khoản nhân viên. Bạn nên chuyển sang Tạm ngưng thay vì xóa vĩnh viễn.',
        );
      }

      final tables = await _db
          .from('DiningTables')
          .select('TableId')
          .eq('BranchId', branchId)
          .limit(1);
      if ((tables as List).isNotEmpty) {
        return ApiResult.failure(
          'HAS_HISTORY:Chi nhánh đang có danh sách bàn. Bạn nên chuyển sang Tạm ngưng thay vì xóa vĩnh viễn.',
        );
      }

      final reservations = await _db
          .from('Reservations')
          .select('ReservationId')
          .eq('BranchId', branchId)
          .limit(1);
      if ((reservations as List).isNotEmpty) {
        return ApiResult.failure(
          'HAS_HISTORY:Chi nhánh đã có lịch sử đặt bàn. Bạn nên chuyển sang Tạm ngưng thay vì xóa vĩnh viễn.',
        );
      }

      await _db.from('Branches').delete().eq('BranchId', branchId);
      return ApiResult.success(null);
    } catch (e) {
      return ApiResult.failure('Không thể xóa chi nhánh: $e');
    }
  }
}
