import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:doanquanlyquananai_mobileapp/core/network/realtime_resync_helper.dart';
import 'package:doanquanlyquananai_mobileapp/services/action_log_service.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_colors.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_theme.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_haptics.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/money_formatter.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/app_shimmer.dart';
import 'package:doanquanlyquananai_mobileapp/services/table_provider.dart';
import 'package:doanquanlyquananai_mobileapp/services/table_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/reservation_service.dart';
import 'package:doanquanlyquananai_mobileapp/models/table/dining_table.dart';
import 'package:doanquanlyquananai_mobileapp/models/reservation/reservation.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/l10n/app_localizations.dart';
import 'package:doanquanlyquananai_mobileapp/services/order_provider.dart';
import 'package:doanquanlyquananai_mobileapp/services/order_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/auth_service.dart';
import 'package:doanquanlyquananai_mobileapp/screens/staff/menu_order_screen.dart';
import 'package:doanquanlyquananai_mobileapp/screens/staff/checkout_screen.dart';
import 'package:doanquanlyquananai_mobileapp/services/branch_service.dart';
import 'package:doanquanlyquananai_mobileapp/models/branch/branch.dart';
import 'package:doanquanlyquananai_mobileapp/config/constants.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/services/slow_dish_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/table_operations_service.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/app_snackbar.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/damage/report_damage_sheet.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/order/slow_dish_recovery_sheet.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/table/table_operations_sheets.dart';

// ─── Enum trạng thái bộ lọc ──────────────────────────────────────
enum _TableFilter { all, available, occupied, reserved, billRequested }

class StaffTablesScreen extends StatefulWidget {
  const StaffTablesScreen({super.key});

  @override
  State<StaffTablesScreen> createState() => _StaffTablesScreenState();
}

class _StaffTablesScreenState extends State<StaffTablesScreen>
    with SingleTickerProviderStateMixin {
  _TableFilter _selectedFilter = _TableFilter.all;
  bool _isCompactThreeCol = false;
  bool _isOwner = false;
  List<Branch> _branches = [];
  int? _selectedBranchId;

  static const List<String> _zoneLabels = [
    'Tất cả',
    'Tầng 1',
    'Tầng 2',
    'Sân vườn',
    'VIP',
  ];
  int _selectedZoneIndex = 0;

  Timer? _clockTimer;
  RealtimeResyncHelper? _resyncHelper;
  RealtimeChannel? _oosChannel;

  @override
  void initState() {
    super.initState();
    _resyncHelper = RealtimeResyncHelper(
      onResync: () {
        if (mounted) {
          context.read<TableProvider>().loadTables(
            branchId: _selectedBranchId,
            showLoading: false,
          );
        }
      },
    )..start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initData();
      _subscribeKitchenOosAlerts();
    });
    _clockTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (mounted) {
        context.read<TableProvider>().loadTables(
          branchId: _selectedBranchId,
          showLoading: false,
        );
      }
    });
  }

  void _subscribeKitchenOosAlerts() {
    try {
      final supabase = Supabase.instance.client;
      _oosChannel = supabase.channel('public:staff_kitchen_oos_alerts')
        ..onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'ActionLogs',
          callback: (payload) {
            if (!mounted) return;
            final record = payload.newRecord;
            if (record['ActionType'] != ActionLogType.kitchenOutOfStock) return;
            final desc = record['Description']?.toString() ?? '';
            String msg = 'Bếp vừa báo hết món ở một bàn.';
            try {
              final decoded = jsonDecode(desc);
              if (decoded is Map && decoded['summary'] != null) {
                msg = decoded['summary'].toString();
              }
            } catch (_) {}
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Row(
                  children: [
                    const Icon(
                      Icons.warning_amber_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '⚠️ $msg',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                backgroundColor: const Color(0xFFD97706),
                behavior: SnackBarBehavior.floating,
                duration: const Duration(seconds: 5),
              ),
            );
          },
        )
        ..subscribe(
          (status, _) => _resyncHelper?.onChannelSubscribeStatus(status),
        );
    } catch (_) {}
  }

  @override
  void dispose() {
    _resyncHelper?.dispose();
    _oosChannel?.unsubscribe();
    _clockTimer?.cancel();
    super.dispose();
  }

  Future<void> _initData() async {
    final auth = context.read<AuthService>();
    final user = auth.currentUser;
    _isOwner = (user?.role == AppConstants.roleOwner);

    if (_isOwner) {
      final res = await BranchService().getBranches();
      if (res.isSuccess && res.data != null && res.data!.isNotEmpty) {
        setState(() {
          _branches = res.data!;
          _selectedBranchId = _branches.first.branchId;
        });
      }
    } else {
      _selectedBranchId = user?.branchId;
    }

    if (mounted) {
      context.read<TableProvider>().loadTables(branchId: _selectedBranchId);
    }
  }

  bool _tableMatchesZone(DiningTable t) {
    if (_selectedZoneIndex == 0) return true;
    final name = t.tableName.toLowerCase();
    switch (_selectedZoneIndex) {
      case 1:
        return name.contains('t1') ||
            name.contains('tầng 1') ||
            name.contains('tang 1') ||
            name.contains('f1');
      case 2:
        return name.contains('t2') ||
            name.contains('tầng 2') ||
            name.contains('tang 2') ||
            name.contains('f2');
      case 3:
        return name.contains('sv') ||
            name.contains('sân vườn') ||
            name.contains('san vuon') ||
            name.contains('garden');
      case 4:
        return name.contains('vip');
      default:
        return true;
    }
  }

  Widget _buildBranchFilter() {
    return Container(
      margin: const EdgeInsets.fromLTRB(
        AppTheme.marginMobile,
        0,
        AppTheme.marginMobile,
        8,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: AppTheme.cardDecoration(
        color: AppColors.surfaceContainerLowest,
        radius: AppTheme.radiusMd,
      ),
      child: Row(
        children: [
          const Icon(Icons.store_rounded, color: AppColors.primary, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: DropdownButtonHideUnderline(
              child: DropdownButton<int?>(
                value: _selectedBranchId,
                isExpanded: true,
                hint: const Text('Chọn chi nhánh'),
                items: _branches
                    .map(
                      (b) => DropdownMenuItem<int?>(
                        value: b.branchId,
                        child: Text(
                          b.name,
                          style: const TextStyle(fontSize: 14),
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (val) {
                  AppHaptics.selection();
                  setState(() => _selectedBranchId = val);
                  context.read<TableProvider>().loadTables(branchId: val);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildZoneTabs() {
    return SizedBox(
      height: 32,
      child: Row(
        children: [
          Expanded(
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(left: AppTheme.marginMobile),
              itemCount: _zoneLabels.length,
              itemBuilder: (context, index) {
                final isSelected = _selectedZoneIndex == index;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: GestureDetector(
                    onTap: () {
                      AppHaptics.selection();
                      setState(() => _selectedZoneIndex = index);
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? AppColors.primary
                            : AppColors.surfaceContainerLowest,
                        borderRadius: BorderRadius.circular(AppTheme.radiusFull),
                        border: Border.all(
                          color: isSelected
                              ? AppColors.primary
                              : AppColors.outlineVariant,
                        ),
                      ),
                      child: Text(
                        _zoneLabels[index],
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: isSelected
                              ? Colors.white
                              : AppColors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 10, left: 4),
            child: InkWell(
              onTap: () {
                AppHaptics.selection();
                setState(() => _isCompactThreeCol = !_isCompactThreeCol);
              },
              borderRadius: BorderRadius.circular(8),
              child: Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: _isCompactThreeCol
                      ? AppColors.primary.withAlpha(22)
                      : AppColors.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _isCompactThreeCol
                        ? AppColors.primary
                        : AppColors.outlineVariant,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _isCompactThreeCol
                          ? Icons.grid_view_rounded
                          : Icons.view_module_rounded,
                      size: 16,
                      color: _isCompactThreeCol
                          ? AppColors.primary
                          : AppColors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _isCompactThreeCol ? '3 cột' : '2 cột',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: _isCompactThreeCol
                            ? AppColors.primary
                            : AppColors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInteractiveStatusBar(
    AppLocalizations l10n, {
    required int total,
    required int availableCount,
    required int occupiedCount,
    required int reservedCount,
    required int billReqCount,
  }) {
    final pills = <({
      _TableFilter filter,
      String label,
      Color color,
    })>[
      (filter: _TableFilter.all, label: '${l10n.translate('all')} ($total)', color: AppColors.primary),
      (filter: _TableFilter.available, label: '${l10n.translate('available')} ($availableCount)', color: AppColors.tableAvailableFg),
      (filter: _TableFilter.occupied, label: '${l10n.translate('occupied')} ($occupiedCount)', color: AppColors.tableOccupiedFg),
      (filter: _TableFilter.reserved, label: '${l10n.translate('reserved')} ($reservedCount)', color: AppColors.tableReservedFg),
      if (billReqCount > 0)
        (filter: _TableFilter.billRequested, label: '💳 Chờ bill ($billReqCount)', color: Colors.amber.shade800),
    ];

    return SizedBox(
      height: 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppTheme.marginMobile),
        itemCount: pills.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, idx) {
          final p = pills[idx];
          final selected = _selectedFilter == p.filter;
          return GestureDetector(
            onTap: () {
              AppHaptics.selection();
              setState(() => _selectedFilter = p.filter);
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 11),
              decoration: BoxDecoration(
                color: selected
                    ? p.color.withAlpha(24)
                    : AppColors.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(100),
                border: Border.all(
                  color: selected ? p.color : AppColors.outlineVariant,
                  width: selected ? 1.3 : 1.0,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (p.filter != _TableFilter.all &&
                      p.filter != _TableFilter.billRequested) ...[
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: p.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                  ],
                  Text(
                    p.label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? p.color : AppColors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Consumer<TableProvider>(
      builder: (context, provider, child) {
        if (provider.isLoading && provider.tables.isEmpty) {
          return const TableGridShimmer();
        }

        final all = provider.tables;

        List<DiningTable> displayTables = all.where((t) {
          final zoneMatch = _tableMatchesZone(t);
          final live = provider.getLiveSummaryForTable(t.tableId);
          final statusMatch = switch (_selectedFilter) {
            _TableFilter.all => true,
            _TableFilter.available => t.status == 0,
            _TableFilter.occupied => t.status == 1,
            _TableFilter.reserved => t.status == 2,
            _TableFilter.billRequested =>
              t.status == 1 && (live?.isBillRequested ?? false),
          };
          return zoneMatch && statusMatch;
        }).toList();

        final availableCount = all.where((t) => t.status == 0).length;
        final occupiedCount = all.where((t) => t.status == 1).length;
        final reservedCount = all.where((t) => t.status == 2).length;
        final billReqCount = all
            .where(
              (t) =>
                  t.status == 1 &&
                  (provider.getLiveSummaryForTable(t.tableId)?.isBillRequested ??
                      false),
            )
            .length;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 6),

            if (_isOwner) ...[_buildBranchFilter(), const SizedBox(height: 6)],

            _buildInteractiveStatusBar(
              l10n,
              total: all.length,
              availableCount: availableCount,
              occupiedCount: occupiedCount,
              reservedCount: reservedCount,
              billReqCount: billReqCount,
            ),

            const SizedBox(height: 8),

            _buildZoneTabs(),
            const SizedBox(height: 10),

            // ─── Table Grid ──────────────────────────────────
            Expanded(
              child: provider.errorMessage != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.wifi_off_rounded,
                            size: 48,
                            color: AppColors.onSurfaceVariant.withAlpha(100),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            provider.errorMessage!,
                            style: const TextStyle(
                              color: AppColors.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 16),
                          TextButton.icon(
                            onPressed: () => context
                                .read<TableProvider>()
                                .loadTables(branchId: _selectedBranchId),
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('Thử lại'),
                          ),
                        ],
                      ),
                    )
                  : displayTables.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.table_restaurant_rounded,
                            size: 52,
                            color: AppColors.outlineVariant,
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'Không có bàn nào',
                            style: TextStyle(
                              color: AppColors.onSurfaceVariant,
                              fontSize: 15,
                            ),
                          ),
                        ],
                      ),
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final cols = _isCompactThreeCol ? 3 : 2;
                        final spacing = _isCompactThreeCol ? 8.0 : 10.0;
                        final targetHeight = _isCompactThreeCol ? 94.0 : 114.0;
                        final cardWidth =
                            (constraints.maxWidth -
                                AppTheme.marginMobile * 2 -
                                spacing * (cols - 1)) /
                            cols;
                        final aspectRatio =
                            (cardWidth / targetHeight).clamp(0.88, 1.95);

                        return RefreshIndicator(
                          color: AppColors.primary,
                          onRefresh: () => context
                              .read<TableProvider>()
                              .loadTables(branchId: _selectedBranchId),
                          child: GridView.builder(
                            padding: const EdgeInsets.fromLTRB(
                              AppTheme.marginMobile,
                              0,
                              AppTheme.marginMobile,
                              AppTheme.marginMobile,
                            ),
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: cols,
                                  childAspectRatio: aspectRatio,
                                  crossAxisSpacing: spacing,
                                  mainAxisSpacing: spacing,
                                ),
                            itemCount: displayTables.length,
                            itemBuilder: (context, index) {
                              final t = displayTables[index];
                              final mergedNames =
                                  provider.getMergedTableNames(t.tableId);
                              final primaryId =
                                  provider.getPrimaryTableIdFor(t.tableId);
                              String? primaryName;
                              if (primaryId != null) {
                                primaryName = provider.tables
                                    .where((x) => x.tableId == primaryId)
                                    .map((x) => x.tableName)
                                    .firstOrNull;
                              }
                              return SmartTableCard(
                                table: t,
                                reservation: provider.getReservationForTable(
                                  t.tableId,
                                ),
                                branchId: _selectedBranchId,
                                mergedTableNames: mergedNames,
                                mergedIntoTableName: primaryName,
                                liveSummary:
                                    provider.getLiveSummaryForTable(t.tableId),
                                isCompact: _isCompactThreeCol,
                              );
                            },
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

// ─── Smart Table Card (Thu gọn & Giàu thông tin POS thực tế) ──────
class SmartTableCard extends StatelessWidget {
  final DiningTable table;
  final Reservation? reservation;
  final int? branchId;
  final List<String> mergedTableNames;
  final String? mergedIntoTableName;
  final TableLiveSummary? liveSummary;
  final bool isCompact;
  final VoidCallback? onTapOverride;

  const SmartTableCard({
    super.key,
    required this.table,
    this.reservation,
    this.branchId,
    this.mergedTableNames = const [],
    this.mergedIntoTableName,
    this.liveSummary,
    this.isCompact = false,
    this.onTapOverride,
  });

  Duration? _realSeatingDuration() {
    if (table.status != 1 || liveSummary == null) return null;
    final diff = DateTime.now().difference(liveSummary!.openedAt);
    return diff.isNegative ? Duration.zero : diff;
  }

  Color _timerColor(Duration d) {
    if (d.inMinutes < 30) return AppColors.kdsNormal;
    if (d.inMinutes < 60) return AppColors.kdsWarning;
    return AppColors.kdsCritical;
  }

  String _formatDuration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    if (h > 0) return '${h}g${m.toString().padLeft(2, '0')}p';
    return '${m}p';
  }

  @override
  Widget build(BuildContext context) {
    final status = table.status;
    final fgColor = AppColors.tableStatusColor(status);
    final borderColor = AppColors.tableStatusBorder(status);

    final realDuration = _realSeatingDuration();
    final res = reservation;
    final int? minsUntilRes = res?.reservedAt
        .difference(DateTime.now())
        .inMinutes;
    final bool isOverdueRes = minsUntilRes != null && minsUntilRes < -15;
    final bool showUpcomingWarning =
        res != null && minsUntilRes != null && minsUntilRes <= 120;

    final isBillReq = status == 1 && (liveSummary?.isBillRequested ?? false);
    final overdueCount = status == 1 ? (liveSummary?.overdueItems ?? 0) : 0;
    final isKitchenReady = status == 1 && (liveSummary?.isKitchenReady ?? false);

    // Huy hiệu góc phải ưu tiên theo mức độ cần chú ý
    String badgeText;
    Color badgeBg;
    Color badgeFg;
    if (status == 1) {
      if (isBillReq) {
        badgeText = isCompact ? '💳 Bill' : '💳 Báo bill';
        badgeBg = Colors.amber.shade700;
        badgeFg = Colors.white;
      } else if (overdueCount > 0) {
        badgeText = '⏰ Trễ $overdueCount';
        badgeBg = AppColors.error;
        badgeFg = Colors.white;
      } else if (isKitchenReady) {
        badgeText = '🍲 Đủ món';
        badgeBg = const Color(0xFF16A34A);
        badgeFg = Colors.white;
      } else if (realDuration != null) {
        badgeText = '⏱ ${_formatDuration(realDuration)}';
        badgeBg = _timerColor(realDuration).withAlpha(24);
        badgeFg = _timerColor(realDuration);
      } else {
        badgeText = 'Đang ăn';
        badgeBg = fgColor.withAlpha(24);
        badgeFg = fgColor;
      }
    } else if (status == 2) {
      badgeText = 'Đã đặt';
      badgeBg = fgColor.withAlpha(26);
      badgeFg = fgColor;
    } else {
      badgeText = 'Trống';
      badgeBg = fgColor.withAlpha(22);
      badgeFg = fgColor;
    }

    return GestureDetector(
      onTap: () async {
        AppHaptics.light();
        if (onTapOverride != null) {
          onTapOverride!();
          return;
        }
        await _handleTableTap(context, AppLocalizations.of(context));
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        decoration: BoxDecoration(
          color: AppColors.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          border: Border.all(
            color: isBillReq
                ? Colors.amber.shade700
                : (overdueCount > 0 ? AppColors.error : borderColor),
            width: (status == 1 || isBillReq || overdueCount > 0) ? 1.4 : 1.0,
          ),
          boxShadow: status == 1
              ? AppTheme.shadowLevel2
              : AppTheme.shadowLevel1,
        ),
        child: Padding(
          padding: EdgeInsets.all(isCompact ? 8 : 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // ── Hàng 1: Tên bàn + Badge trạng thái ưu tiên ──
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Text(
                      table.tableName,
                      style: TextStyle(
                        fontSize: isCompact ? 13 : 15,
                        fontWeight: FontWeight.w800,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: isCompact ? 5 : 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: badgeBg,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        badgeText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: isCompact ? 9.5 : 10.5,
                          fontWeight: FontWeight.w700,
                          color: badgeFg,
                        ),
                      ),
                    ),
                  ),
                ],
              ),

              // ── Hàng 2: Giá trị live / thông tin đặt bàn / sức chứa ──
              if (status == 1) ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        liveSummary != null
                            ? MoneyFormatter.format(liveSummary!.subtotal)
                            : 'Đang mở đơn',
                        style: TextStyle(
                          fontSize: isCompact ? 12.5 : 14,
                          fontWeight: FontWeight.w800,
                          color: AppColors.primary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (!isCompact &&
                        realDuration != null &&
                        (isBillReq || overdueCount > 0 || isKitchenReady)) ...[
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          '⏱ ${_formatDuration(realDuration)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: _timerColor(realDuration),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                // ── Hàng 3: Tiến độ món bếp hoặc nhãn bàn gộp ──
                if (mergedIntoTableName != null || mergedTableNames.isNotEmpty)
                  Text(
                    mergedIntoTableName != null
                        ? '🔗 Gộp với $mergedIntoTableName'
                        : '🔗 Gộp +${mergedTableNames.join(', ')}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: isCompact ? 9.5 : 10.5,
                      color: AppColors.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  )
                else if (liveSummary != null && liveSummary!.totalItems > 0)
                  Row(
                    children: [
                      if (!isCompact) ...[
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: LinearProgressIndicator(
                              value: liveSummary!.doneItems /
                                  liveSummary!.totalItems,
                              minHeight: 4,
                              backgroundColor: Colors.grey.shade200,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                liveSummary!.doneItems ==
                                        liveSummary!.totalItems
                                    ? const Color(0xFF16A34A)
                                    : AppColors.primary,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        child: Text(
                          '${liveSummary!.doneItems}/${liveSummary!.totalItems} món',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: isCompact ? 10 : 10.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  )
                else
                  Text(
                    'Chưa gọi món · ${table.capacity} ghế',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: isCompact ? 9.5 : 10.5,
                      color: AppColors.onSurfaceVariant,
                    ),
                  ),
              ] else if (showUpcomingWarning) ...[
                Text(
                  isOverdueRes
                      ? '⚠️ Quá hẹn ${-minsUntilRes}p'
                      : '⏰ ${DateFormat('HH:mm').format(res.reservedAt)} · ${res.guestCount} khách',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: isCompact ? 10.5 : 11.5,
                    fontWeight: FontWeight.w700,
                    color: isOverdueRes
                        ? Colors.red[800]
                        : const Color(0xFFB45309),
                  ),
                ),
                Text(
                  '${res.customerName} · ${table.capacity} ghế',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: isCompact ? 9.5 : 10.5,
                    color: AppColors.onSurfaceVariant,
                  ),
                ),
              ] else ...[
                Row(
                  children: [
                    Icon(
                      Icons.people_outline_rounded,
                      size: isCompact ? 12 : 13,
                      color: AppColors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        '${table.capacity} ghế',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: isCompact ? 11 : 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (table.branchId != null && branchId == null && !isCompact)
                      Text(
                        'CN ${table.branchId}',
                        style: const TextStyle(
                          fontSize: 10,
                          color: AppColors.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
                Text(
                  status == 2 ? 'Chạm đón khách' : 'Sẵn sàng đón khách',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: isCompact ? 9.5 : 10.5,
                    color: status == 2
                        ? Colors.amber[900]
                        : AppColors.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Luồng chuẩn nhà hàng:
  /// - Nếu bàn Đã đặt (Status = 2): Mở bảng "Thông tin khách đặt bàn trước" để Check-in mở bàn (tự gắn SĐT tích điểm) hoặc Giải phóng bàn (No-show).
  /// - Nếu bàn Trống (Status = 0): Mở bàn & chuyển thẳng vào màn hình Thực đơn chọn món (MenuOrderScreen).
  /// - Nếu bàn Đang có khách (Status = 1): Mở BottomSheet "Chi tiết các món bàn đang dùng" để xem tiến độ Bếp,
  ///   có nút [➕ Gọi thêm / Sửa món] và nút [💳 Báo quầy tính tiền] (hoặc [Thanh toán] nếu là Thu ngân).
  OverlayEntry _pushOrderLoadingOverlay(BuildContext context) {
    final entry = OverlayEntry(
      builder: (_) => const ColoredBox(
        color: Color(0x66000000),
        child: Center(
          child: CircularProgressIndicator(color: AppColors.primary),
        ),
      ),
    );
    Overlay.of(context, rootOverlay: true).insert(entry);
    return entry;
  }

  void _removeOrderLoadingOverlay(OverlayEntry entry) {
    entry.remove();
    entry.dispose();
  }

  Future<void> _handleTableTap(
    BuildContext context,
    AppLocalizations l10n,
  ) async {
    final orderProvider = context.read<OrderProvider>();
    final authService = context.read<AuthService>();
    final tableProvider = context.read<TableProvider>();

    final accountId = authService.currentUser?.accountId;
    final userRole = authService.currentUser?.role ?? AppConstants.roleStaff;
    if (accountId == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Vui lòng đăng nhập lại')));
      return;
    }

    // 1. Nếu bàn đang ở trạng thái ĐÃ ĐẶT (Status = 2) -> Mở bảng Check-in / Giải phóng bàn
    if (table.status == 2) {
      await showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (sheetCtx) => _ReservedTableActionSheet(
          table: table,
          reservation: reservation,
          onReleaseTable: () async {
            Navigator.pop(sheetCtx);
            await TableService().updateStatus(table.tableId, 0);
            if (reservation != null) {
              await ReservationService().cancelReservation(
                reservation!.reservationId,
              );
            }
            if (context.mounted) {
              tableProvider.updateTableStatus(table.tableId, 0);
              tableProvider.loadTables(branchId: branchId, showLoading: false);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Đã giải phóng ${table.tableName} về trạng thái Trống!',
                  ),
                  backgroundColor: AppColors.primary,
                ),
              );
            }
          },
          onCheckInAndOpenTable: () async {
            Navigator.pop(sheetCtx);
            await _openTableAndNavigateToMenu(
              context: context,
              orderProvider: orderProvider,
              tableProvider: tableProvider,
              accountId: accountId,
              reservationToCheckIn: reservation,
            );
          },
        ),
      );
      return;
    }

    // 2. Nếu bàn Trống (0) nhưng có lịch đặt sắp diễn ra trong vòng 90 phút tới -> Cảnh báo xác nhận trước khi xếp khách vãng lai
    if (table.status == 0 && reservation != null) {
      final minsUntil = reservation!.reservedAt
          .difference(DateTime.now())
          .inMinutes;
      if (minsUntil > 0 && minsUntil <= 90) {
        final proceed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('⚠️ Cảnh báo bàn sắp có khách đặt'),
            content: Text(
              '${table.tableName} có lịch đặt của khách "${reservation!.customerName}" (${reservation!.guestCount} người) lúc ${DateFormat('HH:mm').format(reservation!.reservedAt)} (còn $minsUntil phút nữa).\n\nBạn muốn mở bàn cho chính khách đặt này đến sớm hay xếp khách vãng lai?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, null),
                child: const Text('Đóng'),
              ),
              OutlinedButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Khách vãng lai'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Khách đặt đến sớm'),
              ),
            ],
          ),
        );
        if (proceed == null || !context.mounted) return;
        await _openTableAndNavigateToMenu(
          context: context,
          orderProvider: orderProvider,
          tableProvider: tableProvider,
          accountId: accountId,
          reservationToCheckIn: proceed ? reservation : null,
        );
        return;
      }
    }

    // 3. Luồng mở bàn trống bình thường hoặc xem bàn đang ăn (Status = 1)
    final loadingOverlay = _pushOrderLoadingOverlay(context);

    final requestId = orderProvider.beginOpenOrderRequest();
    var staleRequest = false;
    var failedToLoadOrder = false;
    try {
      final fetchCompleted = await orderProvider.fetchOpenOrderForTable(
        table.tableId,
        requestId: requestId,
      );
      staleRequest = !fetchCompleted;
      failedToLoadOrder = orderProvider.error.isNotEmpty;
      if (!staleRequest &&
          !failedToLoadOrder &&
          orderProvider.currentOrder == null &&
          table.status == 0) {
        await orderProvider.createOrder(
          table.tableId,
          accountId,
          requestId: requestId,
        );
        staleRequest = requestId != orderProvider.openOrderRequestId;
        failedToLoadOrder = orderProvider.error.isNotEmpty;
      } else if (!staleRequest &&
          !failedToLoadOrder &&
          orderProvider.currentOrder == null &&
          table.status == 1) {
        orderProvider.setOrderError(
          'Bàn đang báo có khách nhưng không tìm thấy đơn mở. Hãy làm mới danh sách hoặc kiểm tra dữ liệu đơn hàng.',
        );
        failedToLoadOrder = true;
      }
    } finally {
      _removeOrderLoadingOverlay(loadingOverlay);
    }

    if (!context.mounted || staleRequest) return;
    if (failedToLoadOrder) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(orderProvider.error)));
      return;
    }

    final currentOrder = orderProvider.currentOrder;
    if (currentOrder != null) {
      if (table.status == 0) {
        tableProvider.updateTableStatus(table.tableId, 1);
      }

      if (table.status == 1 && currentOrder.items.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Bàn đang có đơn mở nhưng chưa có món. Hãy chọn món để tiếp tục.',
            ),
          ),
        );
      }

      if (table.status == 1 && currentOrder.items.isNotEmpty) {
        final isSecondaryMerged =
            tableProvider.getPrimaryTableIdFor(table.tableId) != null;
        final mergedNames =
            tableProvider.getMergedTableNames(currentOrder.tableId);
        await showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          builder: (sheetCtx) => TableOrderSummarySheet(
            table: table,
            order: currentOrder,
            userRole: userRole,
            accountId: accountId,
            allTables: tableProvider.tables,
            mergedTableNames: mergedNames,
            isSecondaryMergedTable: isSecondaryMerged,
            onRefreshAfterOp: () {
              orderProvider.clear();
              tableProvider.loadTables(branchId: branchId, showLoading: false);
            },
            onUnmergeSecondary: isSecondaryMerged
                ? () async {
                    Navigator.pop(sheetCtx);
                    final res = await TableOperationsService().unmergeTable(
                      primaryOrderId: currentOrder.orderId,
                      secondaryTableId: table.tableId,
                      accountId: accountId,
                    );
                    if (!context.mounted) return;
                    res.fold(
                      onSuccess: (_) {
                        AppSnackbar.showSuccess(
                          context,
                          'Đã tách ${table.tableName} khỏi bàn gộp!',
                        );
                        tableProvider.loadTables(branchId: branchId);
                      },
                      onFailure: (e) => AppSnackbar.showError(context, e),
                    );
                  }
                : null,
            onAddMoreItems: () async {
              Navigator.pop(sheetCtx);
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => MenuOrderScreen(tableName: table.tableName),
                ),
              );
              if (context.mounted) {
                tableProvider.loadTables(branchId: branchId);
              }
            },
            onRequestBillOrCheckout: () async {
              Navigator.pop(sheetCtx);
              if (userRole == AppConstants.roleStaff) {
                await orderProvider.requestPaymentForCurrentOrder();
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        '💳 Đã báo Quầy Thu ngân tính tiền cho ${table.tableName}!',
                      ),
                      backgroundColor: AppColors.primary,
                    ),
                  );
                }
              } else {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => CheckoutScreen(order: currentOrder),
                  ),
                );
                if (context.mounted) {
                  tableProvider.loadTables(branchId: branchId);
                }
              }
            },
          ),
        );
      } else {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => MenuOrderScreen(tableName: table.tableName),
          ),
        );
        if (context.mounted) {
          tableProvider.loadTables(branchId: branchId);
        }
      }
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            orderProvider.error.isNotEmpty
                ? orderProvider.error
                : 'Không thể mở bàn. Vui lòng thử lại.',
          ),
        ),
      );
    }
  }

  Future<void> _openTableAndNavigateToMenu({
    required BuildContext context,
    required OrderProvider orderProvider,
    required TableProvider tableProvider,
    required int accountId,
    Reservation? reservationToCheckIn,
  }) async {
    final loadingOverlay = _pushOrderLoadingOverlay(context);

    final requestId = orderProvider.beginOpenOrderRequest();
    final String? initialNote =
        (reservationToCheckIn != null &&
            reservationToCheckIn.customerPhone.trim().isNotEmpty)
        ? AiTracker.formatCustomerPhoneTag(reservationToCheckIn.customerPhone)
        : null;

    var failedToLoadOrder = false;
    try {
      final fetchCompleted = await orderProvider.fetchOpenOrderForTable(
        table.tableId,
        requestId: requestId,
      );
      if (!fetchCompleted) return;
      failedToLoadOrder = orderProvider.error.isNotEmpty;
      if (!failedToLoadOrder && orderProvider.currentOrder == null) {
        await orderProvider.createOrder(
          table.tableId,
          accountId,
          note: initialNote,
          requestId: requestId,
        );
        failedToLoadOrder = orderProvider.error.isNotEmpty;
      } else if (!failedToLoadOrder &&
          initialNote != null &&
          initialNote.isNotEmpty) {
        // Nếu bàn đã có order nháp, gắn thêm SĐT khách vào bản Note mới nhất trên DB
        await OrderService().patchOrderNote(
          orderProvider.currentOrder!.orderId,
          customerPhone: reservationToCheckIn!.customerPhone,
          tracker: orderProvider.getAiTracker(),
        );
        final refetchCompleted = await orderProvider.fetchOpenOrderForTable(
          table.tableId,
          requestId: requestId,
        );
        if (!refetchCompleted) return;
      }

      // Chỉ đánh dấu phiếu đặt bàn đã nhận bàn ([SEATED]) sau khi tạo/tải Order thành công
      if (!failedToLoadOrder &&
          orderProvider.currentOrder != null &&
          reservationToCheckIn != null) {
        await ReservationService().updateStatus(
          reservationToCheckIn.reservationId,
          1,
          managerNote: reservationToCheckIn.markSeatedManagerNote(),
        );
      }
    } finally {
      _removeOrderLoadingOverlay(loadingOverlay);
    }

    if (!context.mounted || requestId != orderProvider.openOrderRequestId) {
      return;
    }
    if (failedToLoadOrder) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(orderProvider.error)));
      return;
    }
    if (orderProvider.currentOrder != null) {
      tableProvider.updateTableStatus(table.tableId, 1);
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => MenuOrderScreen(tableName: table.tableName),
        ),
      );
      if (context.mounted) {
        tableProvider.loadTables(branchId: branchId);
      }
    }
  }
}

// ─── Bảng Đón Khách Đặt Bàn Trước / Giải Phóng Bàn (Check-in / No-Show) ──
class _ReservedTableActionSheet extends StatelessWidget {
  final DiningTable table;
  final Reservation? reservation;
  final VoidCallback onReleaseTable;
  final VoidCallback onCheckInAndOpenTable;

  const _ReservedTableActionSheet({
    required this.table,
    this.reservation,
    required this.onReleaseTable,
    required this.onCheckInAndOpenTable,
  });

  @override
  Widget build(BuildContext context) {
    final r = reservation;
    final minsUntil = r?.reservedAt.difference(DateTime.now()).inMinutes;
    final isOverdue = minsUntil != null && minsUntil < -15;
    final internalTask = r?.internalStaffTask;

    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 22),
      child: SafeArea(
        top: false,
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

            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF3C7),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.event_seat_rounded,
                    color: Color(0xFFB45309),
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${table.tableName} — Đang giữ chỗ',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        'Sức chứa tiêu chuẩn: ${table.capacity} khách',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            const SizedBox(height: 14),
            const Divider(height: 1),
            const SizedBox(height: 14),

            if (r != null) ...[
              if (isOverdue)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.red[50],
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.red[200]!),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: Colors.red[700],
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Đã quá giờ hẹn ${-minsUntil} phút (Quy định giữ bàn tối đa 15 phút). Bạn có thể liên hệ SĐT khách hoặc giải phóng bàn.',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.red[800],
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              _infoRow(Icons.person_rounded, 'Khách đặt:', r.customerName),
              const SizedBox(height: 8),
              _infoRow(Icons.phone_rounded, 'Số điện thoại:', r.customerPhone),
              const SizedBox(height: 8),
              _infoRow(
                Icons.access_time_filled_rounded,
                'Giờ hẹn đến:',
                DateFormat('HH:mm — dd/MM/yyyy').format(r.reservedAt),
              ),
              const SizedBox(height: 8),
              _infoRow(
                Icons.groups_rounded,
                'Số lượng khách:',
                '${r.guestCount} người',
              ),
              if (r.note != null && r.note!.trim().isNotEmpty) ...[
                const SizedBox(height: 8),
                _infoRow(
                  Icons.sticky_note_2_rounded,
                  'Yêu cầu của khách:',
                  r.note!,
                ),
              ],
              if (internalTask != null && internalTask.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withAlpha(15),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.primary.withAlpha(50)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(
                            Icons.assignment_ind_rounded,
                            size: 15,
                            color: AppColors.primary,
                          ),
                          SizedBox(width: 6),
                          Text(
                            'CHỈ DẪN NỘI BỘ TỪ QUẢN LÝ',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: AppColors.primary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        internalTask,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 8),
              const Text(
                '💡 Khi bấm "Khách nhận bàn", hệ thống tự động gắn SĐT khách vào đơn hàng để tích điểm tại Quầy Thu ngân.',
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.grey,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ] else ...[
              const Text(
                'Bàn này đang được đánh dấu Giữ chỗ trước. Bạn muốn mở bàn đón khách hay giải phóng bàn về trạng thái Trống?',
                style: TextStyle(
                  fontSize: 13,
                  color: AppColors.onSurfaceVariant,
                ),
              ),
            ],

            const SizedBox(height: 18),

            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: onReleaseTable,
                    icon: const Icon(Icons.event_busy_rounded, size: 18),
                    label: const Text(
                      'Khách không đến\n(Giải phóng bàn)',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.error,
                      side: const BorderSide(
                        color: AppColors.error,
                        width: 1.4,
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: onCheckInAndOpenTable,
                    icon: const Icon(Icons.how_to_reg_rounded, size: 18),
                    label: const Text(
                      'Khách nhận bàn\n(Mở bàn gọi món)',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      elevation: 0,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(IconData icon, String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: AppColors.primary),
        const SizedBox(width: 8),
        Text(
          label,
          style: const TextStyle(
            fontSize: 13,
            color: AppColors.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }
}

// ─── Bảng Xem Chi Tiết Món Đã Gọi Của Bàn (Chuẩn POS Nhà Hàng) ──
class TableOrderSummarySheet extends StatelessWidget {
  final DiningTable table;
  final OrderModel order;
  final int userRole;
  final VoidCallback onAddMoreItems;
  final VoidCallback onRequestBillOrCheckout;
  final int? accountId;
  final List<DiningTable> allTables;
  final List<String> mergedTableNames;
  final bool isSecondaryMergedTable;
  final VoidCallback? onRefreshAfterOp;
  final VoidCallback? onUnmergeSecondary;

  const TableOrderSummarySheet({
    super.key,
    required this.table,
    required this.order,
    required this.userRole,
    required this.onAddMoreItems,
    required this.onRequestBillOrCheckout,
    this.accountId,
    this.allTables = const [],
    this.mergedTableNames = const [],
    this.isSecondaryMergedTable = false,
    this.onRefreshAfterOp,
    this.onUnmergeSecondary,
  });

  String _fmtCurrency(double amount) {
    final f = amount.toInt().toString().replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
      (m) => '${m[1]}.',
    );
    return '${f}đ';
  }

  @override
  Widget build(BuildContext context) {
    final isStaff = userRole == AppConstants.roleStaff;
    final isBillReq = AiTracker.isPaymentRequested(order.note);
    final linkedPhone = AiTracker.extractCustomerPhone(order.note);
    final totalQty = order.items.fold<int>(0, (s, i) => s + i.quantity);

    final media = MediaQuery.of(context);
    final bottomSafe = media.viewPadding.bottom > media.padding.bottom
        ? media.viewPadding.bottom
        : media.padding.bottom;

    return Container(
      constraints: BoxConstraints(
        maxHeight: media.size.height * 0.9,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(16, 12, 16, 20 + bottomSafe),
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
            const SizedBox(height: 12),

            // ── Header thông tin bàn & đơn ──
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.primary.withAlpha(20),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.table_restaurant_rounded,
                          color: AppColors.primary,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  table.tableName,
                                  style: const TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w800,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.surfaceContainerHigh,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    'Đơn #${order.orderId}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                if (isBillReq)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.amber[700],
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Text(
                                      '💳 Đã báo bill',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                if (mergedTableNames.isNotEmpty)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.primary.withAlpha(22),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      '🔗 Gộp: ${mergedTableNames.join(', ')}',
                                      style: const TextStyle(
                                        color: AppColors.primary,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Mở lúc ${order.openedAt.hour.toString().padLeft(2, '0')}:${order.openedAt.minute.toString().padLeft(2, '0')} · $totalQty phần${linkedPhone != null ? ' · KH: $linkedPhone' : ''}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.onSurfaceVariant,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            const SizedBox(height: 14),
            const Divider(height: 1),
            const SizedBox(height: 10),

            const Text(
              'DANH SÁCH MÓN BÀN ĐÃ GỌI',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: Colors.grey,
                letterSpacing: 0.6,
              ),
            ),
            const SizedBox(height: 8),

            // ── Danh sách món ăn & tiến độ Bếp ──
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.38,
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: order.items.length,
                separatorBuilder: (_, _) => const Divider(height: 12),
                itemBuilder: (context, idx) {
                  final item = order.items[idx];
                  final isDone = AiTracker.isItemDone(item.note);
                  final isDamage = item.isDamageFee;
                  final cleanNote = AiTracker.cleanDisplayNote(item.note);
                  final sla = SlowDishService.evaluateItemSla(
                    item,
                    orderOpenedAt: order.openedAt,
                  );

                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: isDamage
                              ? AppColors.error.withAlpha(18)
                              : AppColors.primary.withAlpha(18),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          'x${item.quantity}',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
                            color: isDamage ? AppColors.error : AppColors.primary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isDamage && cleanNote.isNotEmpty
                                  ? cleanNote
                                  : item.itemName,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (!isDamage && cleanNote.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  'Ghi chú: $cleanNote',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Colors.amber[900],
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              ),
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isDamage
                                        ? AppColors.error.withAlpha(20)
                                        : (isDone
                                              ? const Color(0xFFDCFCE7)
                                              : const Color(0xFFFEF3C7)),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    isDamage
                                        ? '💥 Phụ thu hư hại'
                                        : (isDone
                                              ? '✅ Bếp đã lên món'
                                              : '⏳ ${sla.elapsedMinutes}p/${sla.targetMinutes}p'),
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                      color: isDamage
                                          ? AppColors.error
                                          : (isDone
                                                ? const Color(0xFF15803D)
                                                : (sla.isOverdue
                                                      ? AppColors.error
                                                      : const Color(0xFFB45309))),
                                    ),
                                  ),
                                ),
                                if (!isDamage && !isDone && item.isUrged)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.deepOrange,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: const Text(
                                      '🔥 Đã hối bếp',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                if (!isDamage &&
                                    !isDone &&
                                    sla.isWarningOrOverdue &&
                                    accountId != null)
                                  InkWell(
                                    onTap: () async {
                                      final changed =
                                          await showModalBottomSheet<bool>(
                                        context: context,
                                        isScrollControlled: true,
                                        backgroundColor: Colors.transparent,
                                        builder: (_) => SlowDishRecoverySheet(
                                          order: order,
                                          targetItem: item,
                                          accountId: accountId!,
                                          userRole: userRole,
                                        ),
                                      );
                                      if (changed == true && context.mounted) {
                                        Navigator.pop(context);
                                        onRefreshAfterOp?.call();
                                      }
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.error.withAlpha(18),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                          color: AppColors.error.withAlpha(70),
                                        ),
                                      ),
                                      child: Text(
                                        sla.isOverdue
                                            ? '⚠️ Trễ +${sla.overdueMinutes}p · Xử lý'
                                            : '⚡ Hối / Xử lý',
                                        style: const TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w800,
                                          color: AppColors.error,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      Text(
                        _fmtCurrency(item.unitPrice * item.quantity),
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),

            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 12),

            // ── Tổng tạm tính ──
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    'Tạm tính (chưa VAT):',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  _fmtCurrency(order.subtotal),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: AppColors.primary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // ── Nghiệp vụ bàn & sự cố (Chuyển/Gộp/Tách/Hư hại/Món chậm) ──
            if (accountId != null) ...[
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    if (allTables.isNotEmpty && !isSecondaryMergedTable) ...[
                      ActionChip(
                        avatar: const Icon(Icons.swap_horiz_rounded, size: 16),
                        label: const Text(
                          'Chuyển bàn',
                          style: TextStyle(fontSize: 12),
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: () async {
                          final ok = await showModalBottomSheet<bool>(
                            context: context,
                            isScrollControlled: true,
                            backgroundColor: Colors.transparent,
                            builder: (_) => TransferTableSheet(
                              order: order,
                              currentTable: table,
                              allTables: allTables,
                              accountId: accountId!,
                            ),
                          );
                          if (ok == true && context.mounted) {
                            Navigator.pop(context);
                            onRefreshAfterOp?.call();
                          }
                        },
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (allTables.isNotEmpty && !isSecondaryMergedTable) ...[
                      ActionChip(
                        avatar: const Icon(Icons.merge_type_rounded, size: 16),
                        label: const Text(
                          'Gộp bàn',
                          style: TextStyle(fontSize: 12),
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: () async {
                          final ok = await showModalBottomSheet<bool>(
                            context: context,
                            isScrollControlled: true,
                            backgroundColor: Colors.transparent,
                            builder: (_) => MergeTablesSheet(
                              primaryOrder: order,
                              primaryTable: table,
                              allTables: allTables,
                              accountId: accountId!,
                            ),
                          );
                          if (ok == true && context.mounted) {
                            Navigator.pop(context);
                            onRefreshAfterOp?.call();
                          }
                        },
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (allTables.isNotEmpty) ...[
                      ActionChip(
                        avatar: const Icon(Icons.call_split_rounded, size: 16),
                        label: const Text(
                          'Tách bill',
                          style: TextStyle(fontSize: 12),
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: () async {
                          final primaryTbl = allTables
                                  .where((t) => t.tableId == order.tableId)
                                  .firstOrNull ??
                              table;
                          final ok = await showModalBottomSheet<bool>(
                            context: context,
                            isScrollControlled: true,
                            backgroundColor: Colors.transparent,
                            builder: (_) => SplitOrderSheet(
                              sourceOrder: order,
                              sourceTable: primaryTbl,
                              allTables: allTables,
                              accountId: accountId!,
                            ),
                          );
                          if (ok == true && context.mounted) {
                            Navigator.pop(context);
                            onRefreshAfterOp?.call();
                          }
                        },
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (isSecondaryMergedTable &&
                        onUnmergeSecondary != null) ...[
                      ActionChip(
                        avatar: const Icon(Icons.link_off_rounded, size: 16),
                        label: const Text(
                          'Tách bàn phụ',
                          style: TextStyle(fontSize: 12),
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: onUnmergeSecondary,
                      ),
                      const SizedBox(width: 6),
                    ],
                    ActionChip(
                      avatar: const Icon(
                        Icons.broken_image_outlined,
                        size: 16,
                        color: AppColors.error,
                      ),
                      label: const Text(
                        'Báo hư hại',
                        style: TextStyle(fontSize: 12),
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: () async {
                        final ok = await showModalBottomSheet<bool>(
                          context: context,
                          isScrollControlled: true,
                          backgroundColor: Colors.transparent,
                          builder: (_) => ReportDamageSheet(
                            branchId: table.branchId ?? order.branchId ?? 1,
                            accountId: accountId!,
                            userRole: userRole,
                            tableId: table.tableId,
                            tableName: table.tableName,
                            orderId: order.orderId,
                          ),
                        );
                        if (ok == true && context.mounted) {
                          Navigator.pop(context);
                          onRefreshAfterOp?.call();
                        }
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],

            // ── Hai nút hành động chính chuẩn nhà hàng ──
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: onAddMoreItems,
                    icon: const Icon(
                      Icons.add_circle_outline_rounded,
                      size: 18,
                    ),
                    label: const Text(
                      'Gọi thêm món',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.primary,
                      side: const BorderSide(
                        color: AppColors.primary,
                        width: 1.5,
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: onRequestBillOrCheckout,
                    icon: Icon(
                      isStaff
                          ? Icons.point_of_sale_rounded
                          : Icons.receipt_long_rounded,
                      size: 18,
                    ),
                    label: Text(
                      isStaff ? 'Báo tính tiền' : 'Thanh toán ngay',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      elevation: 0,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
