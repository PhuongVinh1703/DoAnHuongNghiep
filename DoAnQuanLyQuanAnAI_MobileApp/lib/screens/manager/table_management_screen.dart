import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:doanquanlyquananai_mobileapp/config/constants.dart';
import 'package:doanquanlyquananai_mobileapp/models/branch/branch.dart';
import 'package:doanquanlyquananai_mobileapp/models/table/dining_table.dart';
import 'package:doanquanlyquananai_mobileapp/services/auth_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/branch_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/table_service.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_colors.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_haptics.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_theme.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/app_snackbar.dart';

class TableManagementScreen extends StatefulWidget {
  const TableManagementScreen({super.key});

  @override
  State<TableManagementScreen> createState() => _TableManagementScreenState();
}

class _TableManagementScreenState extends State<TableManagementScreen> {
  final TableService _tableSvc = TableService();
  final BranchService _branchSvc = BranchService();
  final _searchCtrl = TextEditingController();

  List<Branch> _branches = [];
  List<DiningTable> _tables = [];
  int? _selectedBranchId;
  String _managerBranchName = '';
  bool _isOwner = false;
  bool _isLoading = true;
  String _searchQuery = '';
  bool? _activeFilter; // null = tất cả, true = đang mở, false = tạm ẩn

  @override
  void initState() {
    super.initState();
    _initData();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _initData() async {
    final user = context.read<AuthService>().currentUser;
    _isOwner = user?.role == AppConstants.roleOwner;

    final branchRes = await _branchSvc.getBranches();
    if (!mounted) return;

    if (branchRes.isSuccess) {
      _branches = branchRes.data ?? [];
      if (_isOwner) {
        if (_branches.isNotEmpty) {
          _selectedBranchId = _branches.first.branchId;
        }
      } else if (user?.branchId != null) {
        _selectedBranchId = user!.branchId;
        final matched = _branches.where((b) => b.branchId == user.branchId);
        _managerBranchName = matched.isNotEmpty
            ? matched.first.name
            : 'Chi nhánh #${user.branchId}';
      }
    } else if (!_isOwner && user?.branchId != null) {
      _selectedBranchId = user!.branchId;
      _managerBranchName = 'Chi nhánh #${user.branchId}';
    }

    await _loadTables();
  }

  Future<void> _loadTables() async {
    if (_selectedBranchId == null) {
      setState(() {
        _tables = [];
        _isLoading = false;
      });
      return;
    }

    setState(() => _isLoading = true);
    final res = await _tableSvc.getTables(
      branchId: _selectedBranchId,
      includeInactive: true,
    );
    if (!mounted) return;

    setState(() {
      _isLoading = false;
      if (res.isSuccess) {
        _tables = res.data ?? [];
      }
    });
    if (!res.isSuccess && res.error != null) {
      AppSnackbar.showError(context, res.error!);
    }
  }

  List<DiningTable> get _filteredTables {
    final q = _searchQuery.trim().toLowerCase();
    return _tables.where((t) {
      final matchesQuery = q.isEmpty || t.tableName.toLowerCase().contains(q);
      final matchesActive =
          _activeFilter == null || t.isActive == _activeFilter;
      return matchesQuery && matchesActive;
    }).toList();
  }

  void _showTableForm([DiningTable? table]) {
    if (_selectedBranchId == null) {
      AppSnackbar.showError(context, 'Vui lòng chọn chi nhánh trước khi thêm bàn');
      return;
    }
    AppHaptics.light();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _TableFormSheet(
        table: table,
        branchId: _selectedBranchId!,
        service: _tableSvc,
        onSaved: _loadTables,
      ),
    );
  }

  Future<void> _toggleActive(DiningTable table) async {
    AppHaptics.light();
    final action = table.isActive ? 'tạm ẩn' : 'mở lại';
    final confirm = await showConfirmDialog(
      context,
      title: table.isActive ? 'Tạm ẩn bàn' : 'Mở lại bàn',
      content: 'Bạn có chắc muốn $action "${table.tableName}"?',
      confirmText: table.isActive ? 'Tạm ẩn' : 'Mở lại',
      isDangerous: table.isActive,
    );
    if (confirm != true || !mounted) return;

    final res = await _tableSvc.toggleActive(table.tableId);
    if (!mounted) return;
    res.fold(
      onSuccess: (isNowActive) {
        AppSnackbar.showSuccess(
          context,
          isNowActive
              ? 'Đã mở lại "${table.tableName}"'
              : 'Đã tạm ẩn "${table.tableName}"',
        );
        _loadTables();
      },
      onFailure: (err) => AppSnackbar.showError(context, err),
    );
  }

  Future<void> _deleteTable(DiningTable table) async {
    AppHaptics.medium();
    final confirm = await showConfirmDialog(
      context,
      title: 'Xóa bàn',
      content:
          'Bạn có chắc chắn muốn xóa "${table.tableName}"?\n\n'
          'Lưu ý: Chỉ xóa vĩnh viễn được nếu bàn chưa có lịch sử đơn hàng/hóa đơn.',
      confirmText: 'Xóa',
      isDangerous: true,
    );
    if (confirm != true || !mounted) return;

    final res = await _tableSvc.deleteTable(table.tableId);
    if (!mounted) return;

    if (res.isSuccess) {
      AppSnackbar.showSuccess(context, 'Đã xóa "${table.tableName}"');
      _loadTables();
      return;
    }

    final err = res.error ?? 'Không thể xóa bàn';
    if (err.contains('HAS_HISTORY:') && table.isActive) {
      final cleanMsg = err.replaceFirst('HAS_HISTORY:', '').trim();
      final shouldHide = await showConfirmDialog(
        context,
        title: 'Không thể xóa vĩnh viễn',
        content: '$cleanMsg\n\nBạn có muốn chuyển sang Tạm ẩn bàn này ngay không?',
        confirmText: 'Tạm ẩn ngay',
        isDangerous: true,
      );
      if (shouldHide == true && mounted) {
        final toggleRes = await _tableSvc.toggleActive(table.tableId);
        if (!mounted) return;
        toggleRes.fold(
          onSuccess: (_) {
            AppSnackbar.showSuccess(context, 'Đã tạm ẩn "${table.tableName}"');
            _loadTables();
          },
          onFailure: (e) => AppSnackbar.showError(context, e),
        );
      }
    } else {
      AppSnackbar.showError(context, err.replaceFirst('HAS_HISTORY:', '').trim());
    }
  }

  Widget _buildBranchHeader() {
    if (_isOwner) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        margin: const EdgeInsets.only(bottom: 8),
        color: Colors.white,
        child: Row(
          children: [
            const Icon(Icons.store_rounded, color: AppColors.primary, size: 20),
            const SizedBox(width: 8),
            const Text('Chi nhánh:', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(width: 12),
            Expanded(
              child: DropdownButton<int?>(
                value: _selectedBranchId,
                isExpanded: true,
                underline: const SizedBox(),
                hint: const Text('Chọn chi nhánh'),
                items: _branches
                    .map((b) => DropdownMenuItem<int?>(
                          value: b.branchId,
                          child: Text(b.name),
                        ))
                    .toList(),
                onChanged: (val) {
                  AppHaptics.selection();
                  setState(() => _selectedBranchId = val);
                  _loadTables();
                },
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      margin: const EdgeInsets.only(bottom: 8),
      color: Colors.white,
      child: Row(
        children: [
          const Icon(Icons.store_rounded, color: AppColors.primary, size: 20),
          const SizedBox(width: 8),
          const Text(
            'Chi nhánh:',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _managerBranchName.isNotEmpty
                  ? _managerBranchName
                  : 'Chi nhánh của bạn',
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: AppColors.primary,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: AppColors.primary.withAlpha(18),
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Text(
              'Cố định theo quyền QL',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: AppColors.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthService>().currentUser;
    final canManage = user?.role == AppConstants.roleOwner ||
        user?.role == AppConstants.roleManager;

    if (!canManage) {
      return Scaffold(
        appBar: AppBar(title: const Text('Quản lý Bàn')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Bạn không có quyền quản lý danh sách bàn.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      );
    }

    final filtered = _filteredTables;
    final activeCount = _tables.where((t) => t.isActive).length;

    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        elevation: 0,
        title: const Text(
          'Quản lý Bàn',
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loadTables,
            tooltip: 'Làm mới',
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showTableForm(),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add_rounded),
        label: const Text('Thêm bàn', style: TextStyle(fontWeight: FontWeight.w600)),
      ),
      body: Column(
        children: [
          _buildBranchHeader(),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppTheme.marginMobile,
              0,
              AppTheme.marginMobile,
              12,
            ),
            child: Column(
              children: [
                TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _searchQuery = v),
                  decoration: InputDecoration(
                    hintText: 'Tìm theo tên bàn...',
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
                    _FilterPill(
                      label: 'Tất cả (${_tables.length})',
                      selected: _activeFilter == null,
                      onTap: () => setState(() => _activeFilter = null),
                    ),
                    const SizedBox(width: 8),
                    _FilterPill(
                      label: 'Đang mở ($activeCount)',
                      selected: _activeFilter == true,
                      onTap: () => setState(() => _activeFilter = true),
                    ),
                    const SizedBox(width: 8),
                    _FilterPill(
                      label: 'Tạm ẩn (${_tables.length - activeCount})',
                      selected: _activeFilter == false,
                      onTap: () => setState(() => _activeFilter = false),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _selectedBranchId == null
                    ? const Center(
                        child: Text(
                          'Tài khoản chưa được gán chi nhánh.',
                          style: TextStyle(color: AppColors.onSurfaceVariant),
                        ),
                      )
                    : filtered.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.table_restaurant_outlined,
                                  size: 56,
                                  color: AppColors.outlineVariant,
                                ),
                                const SizedBox(height: 12),
                                const Text(
                                  'Chưa có bàn nào trong chi nhánh này',
                                  style: TextStyle(
                                    fontSize: 15,
                                    color: AppColors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _loadTables,
                            child: ListView.separated(
                              padding: const EdgeInsets.fromLTRB(
                                AppTheme.marginMobile,
                                0,
                                AppTheme.marginMobile,
                                96,
                              ),
                              itemCount: filtered.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 10),
                              itemBuilder: (_, idx) {
                                final t = filtered[idx];
                                return _TableManageCard(
                                  table: t,
                                  onEdit: () => _showTableForm(t),
                                  onToggleActive: () => _toggleActive(t),
                                  onDelete: () => _deleteTable(t),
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

class _FilterPill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _FilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.primary.withAlpha(24)
              : AppColors.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(100),
          border: Border.all(
            color: selected ? AppColors.primary : AppColors.outlineVariant,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? AppColors.primary : AppColors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

class _TableManageCard extends StatelessWidget {
  final DiningTable table;
  final VoidCallback onEdit;
  final VoidCallback onToggleActive;
  final VoidCallback onDelete;

  const _TableManageCard({
    required this.table,
    required this.onEdit,
    required this.onToggleActive,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final statusText = switch (table.status) {
      1 => 'Đang có khách',
      2 => 'Đã giữ chỗ',
      _ => 'Trống',
    };
    final statusColor = switch (table.status) {
      1 => AppColors.tableOccupiedFg,
      2 => AppColors.tableReservedFg,
      _ => AppColors.tableAvailableFg,
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        border: Border.all(
          color: table.isActive
              ? AppColors.outlineVariant.withAlpha(70)
              : AppColors.error.withAlpha(60),
        ),
        boxShadow: AppTheme.shadowLevel1,
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: (table.isActive ? AppColors.primary : Colors.grey)
                  .withAlpha(20),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.table_restaurant_rounded,
              color: table.isActive ? AppColors.primary : Colors.grey,
              size: 18,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      table.tableName,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: table.isActive
                            ? const Color(0xFFDCFCE7)
                            : AppColors.errorContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        table.isActive ? 'Đang mở' : 'Tạm ẩn',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: table.isActive
                              ? const Color(0xFF16A34A)
                              : AppColors.error,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '${table.capacity} ghế · $statusText',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: statusColor,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: onEdit,
            icon: const Icon(Icons.edit_outlined, size: 19),
            tooltip: 'Sửa bàn',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            padding: EdgeInsets.zero,
          ),
          IconButton(
            onPressed: onToggleActive,
            icon: Icon(
              table.isActive
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 19,
              color: table.isActive ? Colors.orange[800] : AppColors.success,
            ),
            tooltip: table.isActive ? 'Tạm ẩn bàn' : 'Mở lại bàn',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            padding: EdgeInsets.zero,
          ),
          IconButton(
            onPressed: onDelete,
            icon: const Icon(
              Icons.delete_outline_rounded,
              size: 19,
              color: AppColors.error,
            ),
            tooltip: 'Xóa bàn',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            padding: EdgeInsets.zero,
          ),
        ],
      ),
    );
  }
}

class _TableFormSheet extends StatefulWidget {
  final DiningTable? table;
  final int branchId;
  final TableService service;
  final VoidCallback onSaved;

  const _TableFormSheet({
    this.table,
    required this.branchId,
    required this.service,
    required this.onSaved,
  });

  @override
  State<_TableFormSheet> createState() => _TableFormSheetState();
}

class _TableFormSheetState extends State<_TableFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameCtrl;
  late int _capacity;
  bool _saving = false;

  static const List<String> _zonePrefixes = ['T1', 'T2', 'SV', 'VIP'];
  static const List<int> _capacityPresets = [2, 4, 6, 8, 10];

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.table?.tableName ?? '');
    _capacity = widget.table?.capacity ?? 4;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  void _applyPrefix(String prefix) {
    final current = _nameCtrl.text.trim();
    if (current.isEmpty) {
      _nameCtrl.text = 'Bàn $prefix-';
    } else if (!current.toUpperCase().contains(prefix)) {
      _nameCtrl.text = '$current $prefix';
    }
    _nameCtrl.selection = TextSelection.fromPosition(
      TextPosition(offset: _nameCtrl.text.length),
    );
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);

    final isEdit = widget.table != null;
    final res = isEdit
        ? await widget.service.updateTable(
            tableId: widget.table!.tableId,
            tableName: _nameCtrl.text,
            capacity: _capacity,
          )
        : await widget.service.createTable(
            tableName: _nameCtrl.text,
            capacity: _capacity,
            branchId: widget.branchId,
          );

    if (!mounted) return;
    setState(() => _saving = false);

    res.fold(
      onSuccess: (_) {
        Navigator.pop(context);
        widget.onSaved();
        AppSnackbar.showSuccess(
          context,
          isEdit ? 'Đã cập nhật thông tin bàn' : 'Đã thêm bàn mới',
        );
      },
      onFailure: (err) => AppSnackbar.showError(context, err),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.table != null;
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
                isEdit ? 'Chỉnh sửa Bàn' : 'Thêm Bàn mới',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _nameCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Tên bàn *',
                  hintText: 'Ví dụ: Bàn T1-01, Bàn VIP 1...',
                  prefixIcon: Icon(Icons.table_restaurant_outlined),
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'Vui lòng nhập tên bàn'
                    : null,
              ),
              const SizedBox(height: 12),
              const Text(
                'Gợi ý khu vực (tự khớp bộ lọc sơ đồ bàn):',
                style: TextStyle(fontSize: 12, color: AppColors.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: _zonePrefixes
                    .map((prefix) => ActionChip(
                          label: Text(prefix),
                          onPressed: () => _applyPrefix(prefix),
                        ))
                    .toList(),
              ),
              const SizedBox(height: 14),
              const Text(
                'Sức chứa (số ghế):',
                style: TextStyle(fontSize: 12, color: AppColors.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: _capacityPresets
                    .map(
                      (cap) => ChoiceChip(
                        label: Text('$cap ghế'),
                        selected: _capacity == cap,
                        onSelected: (_) => setState(() => _capacity = cap),
                      ),
                    )
                    .toList(),
              ),
              const SizedBox(height: 20),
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
                          isEdit ? 'Lưu thay đổi' : 'Thêm bàn',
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
