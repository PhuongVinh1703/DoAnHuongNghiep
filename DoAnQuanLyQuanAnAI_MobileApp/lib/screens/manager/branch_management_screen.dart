import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:doanquanlyquananai_mobileapp/config/constants.dart';
import 'package:doanquanlyquananai_mobileapp/models/branch/branch.dart';
import 'package:doanquanlyquananai_mobileapp/services/auth_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/branch_service.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_colors.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_haptics.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_theme.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/app_snackbar.dart';

class BranchManagementScreen extends StatefulWidget {
  const BranchManagementScreen({super.key});

  @override
  State<BranchManagementScreen> createState() => _BranchManagementScreenState();
}

class _BranchManagementScreenState extends State<BranchManagementScreen> {
  final BranchService _svc = BranchService();
  final _searchCtrl = TextEditingController();

  List<Branch> _branches = [];
  bool _isLoading = true;
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _loadBranches();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadBranches() async {
    setState(() => _isLoading = true);
    final res = await _svc.getBranches(includeInactive: true);
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      if (res.isSuccess) {
        _branches = res.data ?? [];
      }
    });
    if (!res.isSuccess && res.error != null) {
      AppSnackbar.showError(context, res.error!);
    }
  }

  List<Branch> get _filteredBranches {
    final q = _searchQuery.trim().toLowerCase();
    if (q.isEmpty) return _branches;
    return _branches.where((b) {
      return b.name.toLowerCase().contains(q) ||
          (b.address ?? '').toLowerCase().contains(q) ||
          (b.phone ?? '').toLowerCase().contains(q);
    }).toList();
  }

  void _showBranchForm([Branch? branch]) {
    AppHaptics.light();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _BranchFormSheet(
        branch: branch,
        service: _svc,
        onSaved: _loadBranches,
      ),
    );
  }

  Future<void> _toggleActive(Branch branch) async {
    AppHaptics.light();
    final action = branch.isActive ? 'tạm ngưng' : 'mở lại';
    final confirm = await showConfirmDialog(
      context,
      title: branch.isActive ? 'Tạm ngưng chi nhánh' : 'Mở lại chi nhánh',
      content: 'Bạn có chắc muốn $action chi nhánh "${branch.name}"?',
      confirmText: branch.isActive ? 'Tạm ngưng' : 'Mở lại',
      isDangerous: branch.isActive,
    );
    if (confirm != true || !mounted) return;

    final res = await _svc.toggleActive(branch.branchId);
    if (!mounted) return;
    res.fold(
      onSuccess: (isNowActive) {
        AppSnackbar.showSuccess(
          context,
          isNowActive
              ? 'Đã mở lại chi nhánh "${branch.name}"'
              : 'Đã tạm ngưng chi nhánh "${branch.name}"',
        );
        _loadBranches();
      },
      onFailure: (err) => AppSnackbar.showError(context, err),
    );
  }

  Future<void> _deleteBranch(Branch branch) async {
    AppHaptics.medium();
    final confirm = await showConfirmDialog(
      context,
      title: 'Xóa chi nhánh',
      content:
          'Bạn có chắc chắn muốn xóa chi nhánh "${branch.name}"?\n\n'
          'Lưu ý: Chỉ xóa vĩnh viễn được khi chi nhánh chưa có nhân viên, bàn ăn hoặc lịch sử đặt bàn.',
      confirmText: 'Xóa',
      isDangerous: true,
    );
    if (confirm != true || !mounted) return;

    final res = await _svc.deleteBranch(branch.branchId);
    if (!mounted) return;

    if (res.isSuccess) {
      AppSnackbar.showSuccess(context, 'Đã xóa chi nhánh "${branch.name}"');
      _loadBranches();
      return;
    }

    final err = res.error ?? 'Không thể xóa chi nhánh';
    if (err.contains('HAS_HISTORY:') && branch.isActive) {
      final cleanMsg = err.replaceFirst('HAS_HISTORY:', '').trim();
      final shouldPause = await showConfirmDialog(
        context,
        title: 'Không thể xóa vĩnh viễn',
        content: '$cleanMsg\n\nBạn có muốn chuyển sang Tạm ngưng ngay không?',
        confirmText: 'Tạm ngưng ngay',
        isDangerous: true,
      );
      if (shouldPause == true && mounted) {
        final toggleRes = await _svc.toggleActive(branch.branchId);
        if (!mounted) return;
        toggleRes.fold(
          onSuccess: (_) {
            AppSnackbar.showSuccess(
              context,
              'Đã tạm ngưng chi nhánh "${branch.name}"',
            );
            _loadBranches();
          },
          onFailure: (e) => AppSnackbar.showError(context, e),
        );
      }
    } else {
      AppSnackbar.showError(context, err.replaceFirst('HAS_HISTORY:', '').trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthService>().currentUser;
    if (user?.role != AppConstants.roleOwner) {
      return Scaffold(
        appBar: AppBar(title: const Text('Quản lý Chi nhánh')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Chỉ Chủ sở hữu mới có quyền thêm, sửa, xóa chi nhánh.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      );
    }

    final filtered = _filteredBranches;
    final activeCount = _branches.where((b) => b.isActive).length;

    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        elevation: 0,
        title: const Text(
          'Quản lý Chi nhánh',
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loadBranches,
            tooltip: 'Làm mới',
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showBranchForm(),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add_business_rounded),
        label: const Text('Thêm chi nhánh', style: TextStyle(fontWeight: FontWeight.w600)),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppTheme.marginMobile,
              4,
              AppTheme.marginMobile,
              12,
            ),
            child: Column(
              children: [
                TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _searchQuery = v),
                  decoration: InputDecoration(
                    hintText: 'Tìm theo tên, địa chỉ, SĐT...',
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    suffixIcon: _searchQuery.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear_rounded, size: 18),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _searchQuery = '');
                            },
                          )
                        : null,
                    filled: true,
                    fillColor: AppColors.surfaceContainerLowest,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: AppColors.outlineVariant),
                    ),
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    _SummaryChip(
                      label: 'Tổng: ${_branches.length}',
                      color: AppColors.primary,
                    ),
                    const SizedBox(width: 8),
                    _SummaryChip(
                      label: 'Đang mở: $activeCount',
                      color: AppColors.success,
                    ),
                    const SizedBox(width: 8),
                    _SummaryChip(
                      label: 'Tạm ngưng: ${_branches.length - activeCount}',
                      color: AppColors.onSurfaceVariant,
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : filtered.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.store_mall_directory_outlined,
                              size: 56,
                              color: AppColors.outlineVariant,
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              'Chưa có chi nhánh nào',
                              style: TextStyle(
                                fontSize: 15,
                                color: AppColors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _loadBranches,
                        child: ListView.separated(
                          padding: const EdgeInsets.fromLTRB(
                            AppTheme.marginMobile,
                            0,
                            AppTheme.marginMobile,
                            96,
                          ),
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 12),
                          itemBuilder: (_, idx) {
                            final b = filtered[idx];
                            return _BranchCard(
                              branch: b,
                              onEdit: () => _showBranchForm(b),
                              onToggleActive: () => _toggleActive(b),
                              onDelete: () => _deleteBranch(b),
                            );
                          },
                        ),
                      ),
          ),
        ],
      ),
    );
  }
}

class _SummaryChip extends StatelessWidget {
  final String label;
  final Color color;

  const _SummaryChip({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withAlpha(20),
        borderRadius: BorderRadius.circular(100),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _BranchCard extends StatelessWidget {
  final Branch branch;
  final VoidCallback onEdit;
  final VoidCallback onToggleActive;
  final VoidCallback onDelete;

  const _BranchCard({
    required this.branch,
    required this.onEdit,
    required this.onToggleActive,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(
          color: branch.isActive
              ? AppColors.outlineVariant.withAlpha(70)
              : AppColors.error.withAlpha(60),
        ),
        boxShadow: AppTheme.shadowLevel1,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: (branch.isActive ? AppColors.primary : Colors.grey)
                      .withAlpha(22),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.storefront_rounded,
                  color: branch.isActive ? AppColors.primary : Colors.grey,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      branch.name,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Mã chi nhánh: CN #${branch.branchId}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: branch.isActive
                      ? const Color(0xFFDCFCE7)
                      : AppColors.errorContainer,
                  borderRadius: BorderRadius.circular(100),
                ),
                child: Text(
                  branch.isActive ? 'Đang mở' : 'Tạm ngưng',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: branch.isActive
                        ? const Color(0xFF16A34A)
                        : AppColors.error,
                  ),
                ),
              ),
            ],
          ),
          if ((branch.address ?? '').isNotEmpty ||
              (branch.phone ?? '').isNotEmpty) ...[
            const SizedBox(height: 12),
            if ((branch.address ?? '').isNotEmpty)
              Row(
                children: [
                  const Icon(
                    Icons.location_on_outlined,
                    size: 16,
                    color: AppColors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      branch.address!,
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppColors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            if ((branch.phone ?? '').isNotEmpty) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  const Icon(
                    Icons.phone_outlined,
                    size: 16,
                    color: AppColors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    branch.phone!,
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ],
          const SizedBox(height: 12),
          const Divider(height: 1),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton.icon(
                onPressed: onEdit,
                icon: const Icon(Icons.edit_outlined, size: 17),
                label: const Text('Sửa'),
              ),
              TextButton.icon(
                onPressed: onToggleActive,
                icon: Icon(
                  branch.isActive
                      ? Icons.pause_circle_outline_rounded
                      : Icons.play_circle_outline_rounded,
                  size: 17,
                  color: branch.isActive ? Colors.orange[800] : AppColors.success,
                ),
                label: Text(
                  branch.isActive ? 'Tạm ngưng' : 'Mở lại',
                  style: TextStyle(
                    color:
                        branch.isActive ? Colors.orange[800] : AppColors.success,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: onDelete,
                icon: const Icon(
                  Icons.delete_outline_rounded,
                  size: 17,
                  color: AppColors.error,
                ),
                label: const Text(
                  'Xóa',
                  style: TextStyle(color: AppColors.error),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BranchFormSheet extends StatefulWidget {
  final Branch? branch;
  final BranchService service;
  final VoidCallback onSaved;

  const _BranchFormSheet({
    this.branch,
    required this.service,
    required this.onSaved,
  });

  @override
  State<_BranchFormSheet> createState() => _BranchFormSheetState();
}

class _BranchFormSheetState extends State<_BranchFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _addressCtrl;
  late final TextEditingController _phoneCtrl;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.branch?.name ?? '');
    _addressCtrl = TextEditingController(text: widget.branch?.address ?? '');
    _phoneCtrl = TextEditingController(text: widget.branch?.phone ?? '');
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _addressCtrl.dispose();
    _phoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);

    final isEdit = widget.branch != null;
    final res = isEdit
        ? await widget.service.updateBranch(
            branchId: widget.branch!.branchId,
            name: _nameCtrl.text,
            address: _addressCtrl.text,
            phone: _phoneCtrl.text,
          )
        : await widget.service.createBranch(
            name: _nameCtrl.text,
            address: _addressCtrl.text,
            phone: _phoneCtrl.text,
          );

    if (!mounted) return;
    setState(() => _saving = false);

    res.fold(
      onSuccess: (_) {
        Navigator.pop(context);
        widget.onSaved();
        AppSnackbar.showSuccess(
          context,
          isEdit ? 'Đã cập nhật chi nhánh' : 'Đã thêm chi nhánh mới',
        );
      },
      onFailure: (err) => AppSnackbar.showError(context, err),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.branch != null;
    final bottom = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + bottom),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                isEdit ? 'Chỉnh sửa Chi nhánh' : 'Thêm Chi nhánh mới',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Tên chi nhánh *',
                  hintText: 'Ví dụ: Chi nhánh Quận 1',
                  prefixIcon: Icon(Icons.storefront_outlined),
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'Vui lòng nhập tên chi nhánh'
                    : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _addressCtrl,
                decoration: const InputDecoration(
                  labelText: 'Địa chỉ',
                  hintText: 'Số nhà, đường, quận/huyện...',
                  prefixIcon: Icon(Icons.location_on_outlined),
                ),
                maxLines: 2,
                minLines: 1,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _phoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  labelText: 'Số điện thoại liên hệ',
                  prefixIcon: Icon(Icons.phone_outlined),
                ),
              ),
              const SizedBox(height: 22),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _saving ? null : _submit,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          isEdit ? 'Lưu thay đổi' : 'Tạo chi nhánh',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
