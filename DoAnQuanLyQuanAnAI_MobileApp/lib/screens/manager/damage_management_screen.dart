import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:doanquanlyquananai_mobileapp/core/constants/app_colors.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/date_utils.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/money_formatter.dart';
import 'package:doanquanlyquananai_mobileapp/models/damage/damage_report.dart';
import 'package:doanquanlyquananai_mobileapp/services/asset_damage_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/auth_service.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/app_snackbar.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/damage/report_damage_sheet.dart';

class DamageManagementScreen extends StatefulWidget {
  const DamageManagementScreen({super.key});

  @override
  State<DamageManagementScreen> createState() => _DamageManagementScreenState();
}

class _DamageManagementScreenState extends State<DamageManagementScreen> {
  final _svc = AssetDamageService();
  List<DamageReport> _reports = [];
  bool _isLoading = true;
  String _filter = 'ALL'; // ALL | PENDING | CUSTOMER | STAFF | RESTAURANT

  @override
  void initState() {
    super.initState();
    _loadReports();
  }

  Future<void> _loadReports() async {
    setState(() => _isLoading = true);
    final user = context.read<AuthService>().currentUser;
    final branchId = user?.role == 0 ? null : user?.branchId;
    final res = await _svc.getDamageReports(branchId: branchId);
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      if (res.isSuccess && res.data != null) {
        _reports = res.data!;
      }
    });
    if (!res.isSuccess && res.error != null) {
      AppSnackbar.showError(context, res.error!);
    }
  }

  List<DamageReport> get _filteredReports {
    switch (_filter) {
      case 'PENDING':
        return _reports.where((r) => r.isPending).toList();
      case DamageCause.customer:
        return _reports
            .where((r) => r.responsibleParty == DamageCause.customer)
            .toList();
      case DamageCause.staff:
        return _reports
            .where((r) => r.responsibleParty == DamageCause.staff)
            .toList();
      case DamageCause.restaurant:
        return _reports
            .where((r) => r.responsibleParty == DamageCause.restaurant)
            .toList();
      default:
        return _reports;
    }
  }

  Future<void> _review(DamageReport report, bool approve) async {
    final user = context.read<AuthService>().currentUser;
    if (user == null) return;
    final res = await _svc.reviewDamageReport(
      report: report,
      approve: approve,
      reviewerAccountId: user.accountId,
    );
    if (!mounted) return;
    res.fold(
      onSuccess: (_) {
        AppSnackbar.showSuccess(
          context,
          approve ? 'Đã duyệt báo cáo hư hại!' : 'Đã từ chối báo cáo.',
        );
        _loadReports();
      },
      onFailure: (e) => AppSnackbar.showError(context, e),
    );
  }

  Future<void> _openCreateSheet() async {
    final user = context.read<AuthService>().currentUser;
    if (user == null) return;
    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ReportDamageSheet(
        branchId: user.branchId ?? 1,
        accountId: user.accountId,
        userRole: user.role,
      ),
    );
    if (created == true) {
      _loadReports();
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalAmount = _reports
        .where((r) => r.status != DamageStatus.rejected)
        .fold<double>(0, (s, r) => s + r.amount);
    final customerBilled = _reports
        .where((r) => r.status == DamageStatus.billed)
        .fold<double>(0, (s, r) => s + r.amount);
    final pendingCount = _reports.where((r) => r.isPending).length;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Quản Lý Hư Hại Tài Sản'),
        backgroundColor: Colors.white,
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loadReports,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openCreateSheet,
        backgroundColor: AppColors.error,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add_rounded),
        label: const Text('Ghi nhận hư hại'),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadReports,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _kpiCard(
                          'Tổng thiệt hại',
                          MoneyFormatter.format(totalAmount),
                          AppColors.error,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _kpiCard(
                          'Khách đã đền',
                          MoneyFormatter.format(customerBilled),
                          AppColors.success,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _kpiCard(
                          'Chờ duyệt',
                          '$pendingCount',
                          Colors.orange,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _filterChip('Tất cả', 'ALL'),
                      _filterChip('Chờ duyệt ($pendingCount)', 'PENDING'),
                      _filterChip('Khách đền', DamageCause.customer),
                      _filterChip('Nhân viên', DamageCause.staff),
                      _filterChip('Hao hụt', DamageCause.restaurant),
                    ],
                  ),
                  const SizedBox(height: 14),
                  if (_filteredReports.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Center(
                        child: Text('Chưa có báo cáo hư hại nào.'),
                      ),
                    )
                  else
                    ..._filteredReports.map(_reportCard),
                ],
              ),
            ),
    );
  }

  Widget _kpiCard(String label, String value, Color color) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: color.withValues(alpha: 0.25)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 11, color: Colors.grey[600]),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w800,
            color: color,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    ),
  );

  Widget _filterChip(String label, String value) => ChoiceChip(
    label: Text(label),
    selected: _filter == value,
    onSelected: (_) => setState(() => _filter = value),
  );

  Widget _reportCard(DamageReport r) {
    final statusColor = r.status == DamageStatus.billed ||
            r.status == DamageStatus.approved
        ? AppColors.success
        : (r.status == DamageStatus.rejected ? Colors.grey : Colors.orange);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${r.quantity}x ${r.assetName}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  DamageStatus.label(r.status),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: statusColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Thiệt hại: ${MoneyFormatter.format(r.amount)} · ${DamageCause.label(r.responsibleParty)}',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            '${r.tableName != null ? '${r.tableName} · ' : ''}${r.orderId != null ? 'Đơn #${r.orderId} · ' : ''}Báo bởi: ${r.reporterName ?? 'NV #${r.reportedBy}'} · ${AppDateUtils.formatDateTime(r.createdAt)}',
            style: TextStyle(fontSize: 11, color: Colors.grey[600]),
          ),
          if (r.note != null && r.note!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Ghi chú: ${r.note}',
              style: TextStyle(
                fontSize: 12,
                color: Colors.grey[700],
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
          if (r.isPending) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _review(r, false),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.error,
                      side: const BorderSide(color: AppColors.error, width: 1.4),
                      minimumSize: const Size.fromHeight(44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    child: const Text('Từ chối'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton(
                    onPressed: () => _review(r, true),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    child: const Text('Duyệt báo cáo'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
