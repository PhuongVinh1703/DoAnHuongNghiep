import 'package:flutter/material.dart';
import 'package:doanquanlyquananai_mobileapp/core/constants/app_colors.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/money_formatter.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/models/table/dining_table.dart';
import 'package:doanquanlyquananai_mobileapp/services/table_operations_service.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/app_snackbar.dart';

/// BottomSheet Chuyển bàn (từ bàn đang ngồi sang bàn trống cùng chi nhánh)
class TransferTableSheet extends StatefulWidget {
  final OrderModel order;
  final DiningTable currentTable;
  final List<DiningTable> allTables;
  final int accountId;

  const TransferTableSheet({
    super.key,
    required this.order,
    required this.currentTable,
    required this.allTables,
    required this.accountId,
  });

  @override
  State<TransferTableSheet> createState() => _TransferTableSheetState();
}

class _TransferTableSheetState extends State<TransferTableSheet> {
  final _reasonCtrl = TextEditingController();
  int? _selectedTableId;
  bool _isSubmitting = false;
  String? _errorMessage;

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  List<DiningTable> get _availableTables {
    final excludedIds = <int>{
      widget.currentTable.tableId,
      widget.order.tableId,
      ...widget.order.mergedTableIds,
    };
    return widget.allTables
        .where(
          (t) =>
              !excludedIds.contains(t.tableId) &&
              t.isActive &&
              t.status == 0 &&
              (widget.currentTable.branchId == null ||
                  t.branchId == null ||
                  t.branchId == widget.currentTable.branchId),
        )
        .toList();
  }

  Future<void> _submit() async {
    if (_selectedTableId == null || _isSubmitting) return;
    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });
    final res = await TableOperationsService().transferTable(
      orderId: widget.order.orderId,
      fromTableId: widget.order.tableId,
      toTableId: _selectedTableId!,
      accountId: widget.accountId,
      reason: _reasonCtrl.text.trim(),
    );
    if (!mounted) return;
    setState(() => _isSubmitting = false);
    res.fold(
      onSuccess: (updated) {
        AppSnackbar.showSuccess(
          context,
          'Đã chuyển đơn #${updated.orderId} sang ${updated.tableName}!',
        );
        Navigator.pop(context, true);
      },
      onFailure: (err) {
        setState(() => _errorMessage = err);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final available = _availableTables;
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
                const Icon(
                  Icons.swap_horiz_rounded,
                  color: AppColors.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Chuyển bàn từ ${widget.currentTable.tableName}',
                    style: const TextStyle(
                      fontSize: 17,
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
            const SizedBox(height: 6),
            Text(
              'Đơn #${widget.order.orderId} · Giữ nguyên món đã gọi và thời gian mở bàn.',
              style: TextStyle(fontSize: 12, color: Colors.grey[700]),
            ),
            const SizedBox(height: 14),
            if (available.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.1),
                  border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text(
                  'Hiện không còn bàn trống phù hợp trong chi nhánh.',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              )
            else ...[
              const Text(
                'Chọn bàn trống đích:',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: available.map((t) {
                  final selected = _selectedTableId == t.tableId;
                  return ChoiceChip(
                    label: Text('${t.tableName} (${t.capacity} chỗ)'),
                    selected: selected,
                    onSelected: (_) =>
                        setState(() => _selectedTableId = t.tableId),
                  );
                }).toList(),
              ),
            ],
            const SizedBox(height: 14),
            TextField(
              controller: _reasonCtrl,
              decoration: InputDecoration(
                labelText: 'Lý do chuyển bàn (tuỳ chọn)',
                hintText: 'VD: Khách muốn đổi chỗ mát hơn / thêm người...',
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
            if (_errorMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF2F2),
                  border: Border.all(color: const Color(0xFFFCA5A5)),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.error_outline_rounded,
                      size: 18,
                      color: AppColors.error,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _errorMessage!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.error,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed:
                    (_selectedTableId == null || _isSubmitting) ? null : _submit,
                icon: _isSubmitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.check_rounded, size: 20),
                label: const Text(
                  'Xác nhận Chuyển bàn',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: const Color(0xFFD6DCE5),
                  disabledForegroundColor: const Color(0xFF475569),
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

/// BottomSheet Gộp bàn (gộp thêm bàn trống hoặc bàn đang có đơn vào bàn chính)
class MergeTablesSheet extends StatefulWidget {
  final OrderModel primaryOrder;
  final DiningTable primaryTable;
  final List<DiningTable> allTables;
  final int accountId;

  const MergeTablesSheet({
    super.key,
    required this.primaryOrder,
    required this.primaryTable,
    required this.allTables,
    required this.accountId,
  });

  @override
  State<MergeTablesSheet> createState() => _MergeTablesSheetState();
}

class _MergeTablesSheetState extends State<MergeTablesSheet> {
  final Set<int> _selectedIds = {};
  bool _isSubmitting = false;

  List<DiningTable> get _candidateTables {
    final alreadyMerged = widget.primaryOrder.mergedTableIds.toSet();
    return widget.allTables
        .where(
          (t) =>
              t.tableId != widget.primaryTable.tableId &&
              !alreadyMerged.contains(t.tableId) &&
              t.isActive &&
              t.status != 2 &&
              (widget.primaryTable.branchId == null ||
                  t.branchId == widget.primaryTable.branchId),
        )
        .toList();
  }

  Future<void> _submit() async {
    if (_selectedIds.isEmpty || _isSubmitting) return;
    setState(() => _isSubmitting = true);
    final res = await TableOperationsService().mergeTables(
      primaryOrderId: widget.primaryOrder.orderId,
      primaryTableId: widget.primaryTable.tableId,
      secondaryTableIds: _selectedIds.toList(),
      accountId: widget.accountId,
    );
    if (!mounted) return;
    setState(() => _isSubmitting = false);
    res.fold(
      onSuccess: (_) {
        AppSnackbar.showSuccess(
          context,
          'Đã gộp ${_selectedIds.length} bàn vào ${widget.primaryTable.tableName}!',
        );
        Navigator.pop(context, true);
      },
      onFailure: (err) => AppSnackbar.showError(context, err),
    );
  }

  @override
  Widget build(BuildContext context) {
    final candidates = _candidateTables;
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
      padding: EdgeInsets.fromLTRB(16, 14, 16, 20 + bottomSafe),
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
                const Icon(Icons.merge_type_rounded, color: AppColors.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Gộp bàn vào ${widget.primaryTable.tableName}',
                    style: const TextStyle(
                      fontSize: 17,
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
            Text(
              'Có thể chọn bàn trống (ghép thêm chỗ) hoặc bàn đang có khách (gộp chung 1 hóa đơn).',
              style: TextStyle(fontSize: 12, color: Colors.grey[700]),
            ),
            const SizedBox(height: 12),
            if (candidates.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text('Không có bàn phù hợp để gộp.'),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: candidates.map((t) {
                  final selected = _selectedIds.contains(t.tableId);
                  final isOccupied = t.status == 1;
                  return FilterChip(
                    label: Text(
                      '${t.tableName}${isOccupied ? ' (Đang ăn)' : ' (Trống)'}',
                    ),
                    selected: selected,
                    onSelected: (val) {
                      setState(() {
                        if (val) {
                          _selectedIds.add(t.tableId);
                        } else {
                          _selectedIds.remove(t.tableId);
                        }
                      });
                    },
                  );
                }).toList(),
              ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed:
                    (_selectedIds.isEmpty || _isSubmitting) ? null : _submit,
                icon: _isSubmitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.check_rounded, size: 20),
                label: Text(
                  'Gộp ${_selectedIds.length} bàn đã chọn',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: const Color(0xFFD6DCE5),
                  disabledForegroundColor: const Color(0xFF475569),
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

/// BottomSheet Tách bill / Tách món sang bàn đích
class SplitOrderSheet extends StatefulWidget {
  final OrderModel sourceOrder;
  final DiningTable sourceTable;
  final List<DiningTable> allTables;
  final int accountId;

  const SplitOrderSheet({
    super.key,
    required this.sourceOrder,
    required this.sourceTable,
    required this.allTables,
    required this.accountId,
  });

  @override
  State<SplitOrderSheet> createState() => _SplitOrderSheetState();
}

class _SplitOrderSheetState extends State<SplitOrderSheet> {
  final Map<int, int> _splitQty = {};
  int? _targetTableId;
  bool _isSubmitting = false;

  List<DiningTable> get _targetTables {
    return widget.allTables
        .where(
          (t) =>
              t.tableId != widget.sourceTable.tableId &&
              t.isActive &&
              t.status != 2 &&
              (widget.sourceTable.branchId == null ||
                  t.branchId == widget.sourceTable.branchId),
        )
        .toList();
  }

  Future<void> _submit() async {
    if (_targetTableId == null || _isSubmitting) return;
    setState(() => _isSubmitting = true);
    final res = await TableOperationsService().splitOrder(
      sourceOrderId: widget.sourceOrder.orderId,
      sourceTableId: widget.sourceTable.tableId,
      splitQtyByOrderItemId: _splitQty,
      targetTableId: _targetTableId!,
      accountId: widget.accountId,
    );
    if (!mounted) return;
    setState(() => _isSubmitting = false);
    res.fold(
      onSuccess: (newOrder) {
        AppSnackbar.showSuccess(
          context,
          'Đã tách món sang đơn #${newOrder.orderId} (${newOrder.tableName})!',
        );
        Navigator.pop(context, true);
      },
      onFailure: (err) => AppSnackbar.showError(context, err),
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeItems =
        widget.sourceOrder.items.where((i) => !i.isDeleted).toList();
    final totalSelected = _splitQty.values.fold<int>(0, (s, q) => s + q);
    final targets = _targetTables;
    final media = MediaQuery.of(context);
    final bottomSafe = media.viewInsets.bottom > 0
        ? media.viewInsets.bottom
        : (media.viewPadding.bottom > media.padding.bottom
            ? media.viewPadding.bottom
            : media.padding.bottom);

    return Container(
      constraints: BoxConstraints(
        maxHeight: media.size.height * 0.9,
      ),
      padding: EdgeInsets.fromLTRB(16, 14, 16, 20 + bottomSafe),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.call_split_rounded, color: AppColors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Tách món / Tách bill (${widget.sourceTable.tableName})',
                  style: const TextStyle(
                    fontSize: 17,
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
          const SizedBox(height: 6),
          const Text(
            '1. Chọn bàn nhận món tách:',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: targets.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, idx) {
                final t = targets[idx];
                final isMergedChild =
                    widget.sourceOrder.mergedTableIds.contains(t.tableId);
                return ChoiceChip(
                  label: Text(
                    '${t.tableName}${isMergedChild ? ' (Bàn phụ)' : ''}',
                  ),
                  selected: _targetTableId == t.tableId,
                  onSelected: (_) => setState(() => _targetTableId = t.tableId),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            '2. Chọn số lượng món cần tách:',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
          const SizedBox(height: 6),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: activeItems.length,
              separatorBuilder: (_, _) => const Divider(height: 10),
              itemBuilder: (_, idx) {
                final item = activeItems[idx];
                final chosen = _splitQty[item.orderItemId] ?? 0;
                final cleanNote = AiTracker.cleanDisplayNote(item.note);
                return Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.itemName,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                          Text(
                            'Hiện có: ${item.quantity} · ${MoneyFormatter.format(item.unitPrice)}${cleanNote.isNotEmpty ? ' · $cleanNote' : ''}',
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.grey[700],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.remove_circle_outline),
                          visualDensity: VisualDensity.compact,
                          onPressed: chosen > 0
                              ? () => setState(
                                    () => _splitQty[item.orderItemId] =
                                        chosen - 1,
                                  )
                              : null,
                        ),
                        Text(
                          '$chosen',
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 14,
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.add_circle_outline),
                          visualDensity: VisualDensity.compact,
                          onPressed: chosen < item.quantity
                              ? () => setState(
                                    () => _splitQty[item.orderItemId] =
                                        chosen + 1,
                                  )
                              : null,
                        ),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed:
                  (_targetTableId == null || totalSelected <= 0 || _isSubmitting)
                      ? null
                      : _submit,
              icon: _isSubmitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.check_rounded, size: 20),
              label: Text(
                'Tách $totalSelected phần sang bàn đã chọn',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                disabledBackgroundColor: const Color(0xFFD6DCE5),
                disabledForegroundColor: const Color(0xFF475569),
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
    );
  }
}
