import 'package:flutter/material.dart';
import 'package:doanquanlyquananai_mobileapp/core/constants/app_colors.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/money_formatter.dart';
import 'package:doanquanlyquananai_mobileapp/models/damage/damage_report.dart';
import 'package:doanquanlyquananai_mobileapp/services/asset_damage_service.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/app_snackbar.dart';

/// BottomSheet Ghi nhận hư hại tài sản tại bàn hoặc sự cố nội bộ
class ReportDamageSheet extends StatefulWidget {
  final int branchId;
  final int accountId;
  final int userRole;
  final int? tableId;
  final String? tableName;
  final int? orderId;

  const ReportDamageSheet({
    super.key,
    required this.branchId,
    required this.accountId,
    required this.userRole,
    this.tableId,
    this.tableName,
    this.orderId,
  });

  @override
  State<ReportDamageSheet> createState() => _ReportDamageSheetState();
}

class _ReportDamageSheetState extends State<ReportDamageSheet> {
  final _nameCtrl = TextEditingController();
  final _costCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();

  List<AssetTemplate> _assets = AssetDamageService.defaultAssets;
  AssetTemplate? _selectedTemplate;
  int _qty = 1;
  String _cause = DamageCause.customer;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    if (widget.orderId == null) {
      _cause = DamageCause.restaurant;
    }
    _applyTemplate(AssetDamageService.defaultAssets.first);
    _loadAssets();
  }

  Future<void> _loadAssets() async {
    final loaded = await AssetDamageService().getAssets(
      branchId: widget.branchId,
    );
    if (!mounted || loaded.isEmpty) return;
    setState(() {
      _assets = loaded;
      _applyTemplate(loaded.first);
    });
  }

  void _applyTemplate(AssetTemplate t) {
    _selectedTemplate = t;
    _nameCtrl.text = t.name;
    _costCtrl.text = t.unitCost.toInt().toString();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _costCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSubmitting) return;
    final unitCost = double.tryParse(_costCtrl.text.trim()) ?? -1;
    if (unitCost < 0) {
      AppSnackbar.showError(context, 'Đơn giá đền bù không hợp lệ.');
      return;
    }
    setState(() => _isSubmitting = true);

    final res = await AssetDamageService().createDamageReport(
      branchId: widget.branchId,
      assetName: _nameCtrl.text.trim(),
      assetId: _selectedTemplate?.assetId,
      tableId: widget.tableId,
      tableName: widget.tableName,
      orderId: widget.orderId,
      quantity: _qty,
      unitCost: unitCost,
      responsibleParty: _cause,
      note: _noteCtrl.text.trim(),
      reportedBy: widget.accountId,
      reporterRole: widget.userRole,
    );

    if (!mounted) return;
    setState(() => _isSubmitting = false);
    res.fold(
      onSuccess: (report) {
        final msg = report.status == DamageStatus.billed
            ? 'Đã cộng phụ thu đền bù ${MoneyFormatter.format(report.amount)} vào hóa đơn!'
            : 'Đã ghi nhận báo cáo hư hại (${DamageStatus.label(report.status)}).';
        AppSnackbar.showSuccess(context, msg);
        Navigator.pop(context, true);
      },
      onFailure: (err) => AppSnackbar.showError(context, err),
    );
  }

  InputDecoration _sheetInputDecoration(String label) => InputDecoration(
    labelText: label,
    filled: true,
    fillColor: const Color(0xFFF8FAFC),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: AppColors.primary, width: 1.8),
    ),
    isDense: true,
  );

  @override
  Widget build(BuildContext context) {
    final unitCost = double.tryParse(_costCtrl.text.trim()) ?? 0;
    final totalAmount = unitCost * _qty;
    final media = MediaQuery.of(context);
    final bottomSafe = media.viewInsets.bottom > 0
        ? media.viewInsets.bottom
        : (media.viewPadding.bottom > media.padding.bottom
            ? media.viewPadding.bottom
            : media.padding.bottom);

    return Container(
      constraints: BoxConstraints(
        maxHeight: media.size.height * 0.92,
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
                  Icons.broken_image_outlined,
                  color: AppColors.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.tableName != null
                        ? 'Báo hư hại tài sản (${widget.tableName})'
                        : 'Ghi nhận hư hại tài sản',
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
            const SizedBox(height: 8),
            const Text(
              'Chọn nhanh tài sản:',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: AppColors.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _assets.map((t) {
                final selected = _selectedTemplate?.name == t.name;
                return ChoiceChip(
                  label: Text(
                    '${t.name} (${MoneyFormatter.format(t.unitCost)})',
                  ),
                  selected: selected,
                  onSelected: (_) => setState(() => _applyTemplate(t)),
                );
              }).toList(),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _nameCtrl,
              decoration: _sheetInputDecoration('Tên tài sản / Vật dụng'),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _costCtrl,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() {}),
                    decoration: _sheetInputDecoration('Đơn giá (đ)'),
                  ),
                ),
                const SizedBox(width: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    border: Border.all(color: const Color(0xFF94A3B8)),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.remove),
                        visualDensity: VisualDensity.compact,
                        onPressed: _qty > 1
                            ? () => setState(() => _qty--)
                            : null,
                      ),
                      Text(
                        '$_qty',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                          color: AppColors.onSurface,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.add),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setState(() => _qty++),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            const Text(
              'Bên chịu trách nhiệm:',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: AppColors.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (widget.orderId != null)
                  ChoiceChip(
                    label: const Text('Khách làm vỡ (Tính vào bill)'),
                    selected: _cause == DamageCause.customer,
                    onSelected: (_) =>
                        setState(() => _cause = DamageCause.customer),
                  ),
                ChoiceChip(
                  label: const Text('Nhân viên làm hỏng'),
                  selected: _cause == DamageCause.staff,
                  onSelected: (_) =>
                      setState(() => _cause = DamageCause.staff),
                ),
                ChoiceChip(
                  label: const Text('Hao mòn / Nhà hàng chịu'),
                  selected: _cause == DamageCause.restaurant,
                  onSelected: (_) =>
                      setState(() => _cause = DamageCause.restaurant),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _noteCtrl,
              decoration: _sheetInputDecoration('Mô tả sự cố (tuỳ chọn)'),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: const Color(0xFFFEF2F2),
                border: Border.all(color: const Color(0xFFFECACA)),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Flexible(
                    child: Text(
                      'Tổng giá trị thiệt hại:',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: AppColors.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    MoneyFormatter.format(totalAmount),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: AppColors.error,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _isSubmitting ? null : _submit,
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
                  _cause == DamageCause.customer && widget.orderId != null
                      ? 'Xác nhận & Cộng phụ thu vào Đơn'
                      : 'Gửi báo cáo hư hại',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.error,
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
