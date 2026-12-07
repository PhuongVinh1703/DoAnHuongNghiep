import 'package:flutter/material.dart';
import 'package:doanquanlyquananai_mobileapp/config/constants.dart';
import 'package:doanquanlyquananai_mobileapp/core/constants/app_colors.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order_item.dart';
import 'package:doanquanlyquananai_mobileapp/services/slow_dish_service.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/app_snackbar.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/order/manager_void_approval_dialog.dart';

/// BottomSheet xử lý lên món chậm: Hối bếp / Hủy món miễn phạt / Áp giảm giá thiện chí
class SlowDishRecoverySheet extends StatefulWidget {
  final OrderModel order;
  final OrderItem? targetItem;
  final int accountId;
  final int userRole;

  const SlowDishRecoverySheet({
    super.key,
    required this.order,
    this.targetItem,
    required this.accountId,
    required this.userRole,
  });

  @override
  State<SlowDishRecoverySheet> createState() => _SlowDishRecoverySheetState();
}

class _SlowDishRecoverySheetState extends State<SlowDishRecoverySheet> {
  final _reasonCtrl = TextEditingController();
  double _discountPct = 5.0;
  bool _isSubmitting = false;

  bool get _canApproveHighDiscount =>
      widget.userRole == AppConstants.roleOwner ||
      widget.userRole == AppConstants.roleManager;

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _urgeKitchen() async {
    if (widget.targetItem == null || _isSubmitting) return;
    setState(() => _isSubmitting = true);
    final res = await SlowDishService().urgeItem(
      orderId: widget.order.orderId,
      item: widget.targetItem!,
      accountId: widget.accountId,
    );
    if (!mounted) return;
    setState(() => _isSubmitting = false);
    res.fold(
      onSuccess: (_) {
        AppSnackbar.showSuccess(
          context,
          'Đã gửi hối bếp ưu tiên món "${widget.targetItem!.itemName}"!',
        );
        Navigator.pop(context, true);
      },
      onFailure: (e) => AppSnackbar.showError(context, e),
    );
  }

  Future<void> _cancelNoPenalty() async {
    if (widget.targetItem == null || _isSubmitting) return;
    setState(() => _isSubmitting = true);
    final res = await SlowDishService().cancelOverdueItemWithoutPenalty(
      orderId: widget.order.orderId,
      item: widget.targetItem!,
      accountId: widget.accountId,
      reason: _reasonCtrl.text.trim(),
    );
    if (!mounted) return;
    setState(() => _isSubmitting = false);
    res.fold(
      onSuccess: (_) {
        AppSnackbar.showSuccess(
          context,
          'Đã hủy món trễ "${widget.targetItem!.itemName}" (không tính tiền).',
        );
        Navigator.pop(context, true);
      },
      onFailure: (e) => AppSnackbar.showError(context, e),
    );
  }

  Future<void> _applyDiscount() async {
    if (_isSubmitting) return;
    int? approvedByManagerId;
    var reason = _reasonCtrl.text.trim().isEmpty
        ? 'Bồi hoàn lên món chậm'
        : _reasonCtrl.text.trim();

    if (!_canApproveHighDiscount) {
      final approval = await ManagerVoidApprovalDialog.show(
        context,
        currentAccountId: widget.accountId,
        currentUserRole: widget.userRole,
        title: 'Phê duyệt bồi hoàn SLA (-${_discountPct.toInt()}%)',
        subtitle:
            'Giảm giá bồi hoàn SLA cần Quản lý hoặc Chủ quán xác nhận phê duyệt.',
        reasonHint: 'VD: Khách đợi quá SLA 20 phút...',
        requireReason: false,
      );
      if (approval == null || !mounted) return;
      approvedByManagerId = approval.managerAccountId;
      if (approval.reason.isNotEmpty) {
        reason = approval.reason;
      }
    }

    setState(() => _isSubmitting = true);
    final res = await SlowDishService().applyServiceRecoveryDiscount(
      orderId: widget.order.orderId,
      discountPercent: _discountPct,
      reason: reason,
      accountId: widget.accountId,
      userRole: widget.userRole,
      approvedByManagerId: approvedByManagerId,
    );
    if (!mounted) return;
    setState(() => _isSubmitting = false);
    res.fold(
      onSuccess: (_) {
        AppSnackbar.showSuccess(
          context,
          'Đã áp giảm giá bồi hoàn ${_discountPct.toInt()}% vào Đơn #${widget.order.orderId}!',
        );
        Navigator.pop(context, true);
      },
      onFailure: (e) => AppSnackbar.showError(context, e),
    );
  }

  @override
  Widget build(BuildContext context) {
    final discountOptions = _canApproveHighDiscount
        ? [5.0, 10.0, 15.0, 20.0, 30.0]
        : [5.0, 10.0];

    final media = MediaQuery.of(context);
    final bottomSafe = media.viewInsets.bottom > 0
        ? media.viewInsets.bottom
        : (media.viewPadding.bottom > media.padding.bottom
            ? media.viewPadding.bottom
            : media.padding.bottom);

    return Container(
      constraints: BoxConstraints(
        maxHeight: media.size.height * 0.88,
      ),
      padding: EdgeInsets.fromLTRB(
        16,
        14,
        16,
        20 + bottomSafe,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.schedule_rounded, color: Colors.deepOrange),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.targetItem != null
                        ? 'Xử lý món chậm: ${widget.targetItem!.itemName}'
                        : 'Bồi hoàn phục vụ chậm (Đơn #${widget.order.orderId})',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: AppColors.onSurface,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (widget.targetItem != null) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ElevatedButton.icon(
                    onPressed: _isSubmitting ? null : _urgeKitchen,
                    icon: const Icon(Icons.local_fire_department_rounded, size: 18),
                    label: const Text('Hối bếp ưu tiên'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.deepOrange,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(0, 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _isSubmitting ? null : _cancelNoPenalty,
                    icon: const Icon(Icons.cancel_outlined, size: 18),
                    label: const Text('Hủy món (Miễn phí)'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.error,
                      side: const BorderSide(color: AppColors.error, width: 1.5),
                      minimumSize: const Size(0, 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                    ),
                  ),
                ],
              ),
              const Divider(height: 24),
            ],
            const Text(
              'Giảm giá thiện chí (Áp thẳng vào hóa đơn):',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: AppColors.onSurface,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              _canApproveHighDiscount
                  ? 'Quyền Quản lý: tối đa 50% (chọn nhanh tới 30%).'
                  : 'Nhân viên chọn mức bồi hoàn — cần Quản lý nhập tài khoản xác nhận.',
              style: TextStyle(fontSize: 11, color: Colors.grey[700]),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: discountOptions.map((pct) {
                return ChoiceChip(
                  label: Text('-${pct.toInt()}%'),
                  selected: _discountPct == pct,
                  onSelected: (_) => setState(() => _discountPct = pct),
                );
              }).toList(),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _reasonCtrl,
              decoration: InputDecoration(
                labelText: 'Ghi chú / Lý do xử lý',
                hintText: 'VD: Khách đợi lâu quá SLA 20p...',
                filled: true,
                fillColor: const Color(0xFFF8FAFC),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 13,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
                ),
                isDense: true,
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _isSubmitting ? null : _applyDiscount,
                icon: const Icon(Icons.discount_outlined, size: 19),
                label: Text(
                  'Áp giảm giá bồi hoàn -${_discountPct.toInt()}%',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(52),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 13,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
