import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:doanquanlyquananai_mobileapp/core/network/realtime_resync_helper.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_colors.dart';
import 'package:doanquanlyquananai_mobileapp/config/constants.dart';
import 'package:doanquanlyquananai_mobileapp/services/auth_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/branch_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/locale_service.dart';
import 'package:doanquanlyquananai_mobileapp/l10n/app_localizations.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/app_bottom_nav.dart';
import 'package:doanquanlyquananai_mobileapp/screens/staff/staff_order_screen.dart';
import 'package:doanquanlyquananai_mobileapp/screens/staff/staff_tables_screen.dart';
import 'package:doanquanlyquananai_mobileapp/screens/profile_screen.dart';

class CashierMainScreen extends StatefulWidget {
  const CashierMainScreen({super.key});

  @override
  State<CashierMainScreen> createState() => _CashierMainScreenState();
}

class _CashierMainScreenState extends State<CashierMainScreen> {
  int _currentIndex = 0;
  String? _branchName;
  int _billReqCount = 0;
  RealtimeChannel? _ordersChannel;
  late final RealtimeResyncHelper _resyncHelper;

  @override
  void initState() {
    super.initState();
    _resyncHelper = RealtimeResyncHelper(onResync: _fetchBillReqCount)..start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadBranchName();
      _fetchBillReqCount();
      _subscribeToOrderChanges();
    });
  }

  @override
  void dispose() {
    _resyncHelper.dispose();
    _ordersChannel?.unsubscribe();
    super.dispose();
  }

  Future<void> _loadBranchName() async {
    final user = context.read<AuthService>().currentUser;
    if (user?.branchId != null) {
      try {
        final res = await BranchService().getBranches();
        if (res.isSuccess && res.data != null) {
          final branch = res.data!.firstWhere(
            (b) => b.branchId == user!.branchId,
          );
          if (mounted) setState(() => _branchName = branch.name);
        }
      } catch (_) {}
    }
  }

  Future<void> _fetchBillReqCount() async {
    if (!mounted) return;
    try {
      final user = context.read<AuthService>().currentUser;
      final branchId = user?.branchId;
      final isOwner = user?.role == AppConstants.roleOwner;

      final supabase = Supabase.instance.client;
      Future<List<dynamic>> runBillReqQuery(bool withStructuredCols) async {
        final cols = withStructuredCols
            ? 'OrderId, Note, TableId, IsPaymentRequested, DiningTables!inner(BranchId, TableName)'
            : 'OrderId, Note, TableId, DiningTables!inner(BranchId, TableName)';
        var query = supabase.from('Orders').select(cols).eq('Status', 0);
        if (!isOwner && branchId != null) {
          query = query.eq('DiningTables.BranchId', branchId);
        }
        return await query;
      }

      List<dynamic> res;
      try {
        res = await runBillReqQuery(true);
      } on PostgrestException catch (pe) {
        if (pe.code == '42703' || pe.code == 'PGRST204') {
          res = await runBillReqQuery(false);
        } else {
          rethrow;
        }
      }

      final list = res
          .where(
            (o) =>
                (o['IsPaymentRequested'] == true) ||
                AiTracker.isPaymentRequested(o['Note']?.toString()),
          )
          .toList();

      if (mounted) {
        setState(() => _billReqCount = list.length);
      }
    } catch (_) {}
  }

  void _subscribeToOrderChanges() {
    try {
      final supabase = Supabase.instance.client;
      _ordersChannel = supabase.channel('public:cashier_orders_channel')
        ..onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'Orders',
          callback: (payload) async {
            await _fetchBillReqCount();

            if (payload.eventType == PostgresChangeEvent.update) {
              final newRecord = payload.newRecord;
              final oldRecord = payload.oldRecord;
              final status = newRecord['Status'];
              final note = newRecord['Note']?.toString() ?? '';
              final oldNote = oldRecord['Note']?.toString() ?? '';

              final nowBillReq = (newRecord['IsPaymentRequested'] == true) ||
                  AiTracker.isPaymentRequested(note);
              final wasBillReq = (oldRecord['IsPaymentRequested'] == true) ||
                  AiTracker.isPaymentRequested(oldNote);

              if (status == 0 && nowBillReq && !wasBillReq) {
                final tableId = newRecord['TableId'];
                if (!mounted || tableId == null) return;

                final user = context.read<AuthService>().currentUser;
                final myBranchId = user?.branchId;
                final isOwner = user?.role == AppConstants.roleOwner;

                String tableLabel = 'Bàn $tableId';
                try {
                  final tbl = await supabase
                      .from('DiningTables')
                      .select('TableName, BranchId')
                      .eq('TableId', tableId)
                      .maybeSingle();
                  if (tbl != null) {
                    final tblBranch = tbl['BranchId'] as int?;
                    if (!isOwner && myBranchId != null && tblBranch != myBranchId) {
                      return; // Không hiển thị thông báo của chi nhánh khác
                    }
                    tableLabel = tbl['TableName']?.toString() ?? tableLabel;
                  }
                } catch (_) {}

                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Row(
                        children: [
                          const Icon(Icons.point_of_sale_rounded,
                              color: Colors.white),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '💳 $tableLabel vừa yêu cầu thanh toán tại quầy!',
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                      backgroundColor: Colors.amber[800],
                      behavior: SnackBarBehavior.floating,
                      duration: const Duration(seconds: 4),
                    ),
                  );
                }
              }
            }
          },
        )
        ..subscribe(
          (status, _) => _resyncHelper.onChannelSubscribeStatus(status),
        );
    } catch (_) {}
  }

  final _screens = const [
    StaffOrderScreen(isCashierMode: true),
    StaffTablesScreen(),
    ProfileScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthService>().currentUser;

    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: Navigator.canPop(context)
            ? IconButton(
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => Navigator.maybePop(context),
              )
            : null,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Flexible(child: Text(
                  AppConstants.appName,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                 maxLines: 1, overflow: TextOverflow.ellipsis )),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.amber.withAlpha(40),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.amber.withAlpha(120)),
                  ),
                  child: Text(
                    '💳 Thu ngân',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: Colors.amber[900],
                    ),
                  ),
                ),
              ],
            ),
            if (user != null)
              Text(
                '${user.fullName}${_branchName != null ? ' - $_branchName' : (user.branchId != null ? ' - Chi nhánh ${user.branchId}' : '')}',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: AppColors.onSurfaceVariant,
                    ),
              ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.language_rounded),
            onPressed: () => context.read<LocaleService>().toggleLocale(),
            tooltip: AppLocalizations.of(context).translate('language'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _screens[_currentIndex],
      bottomNavigationBar: AppBottomNav(
        currentIndex: _currentIndex,
        onTap: (index) => setState(() => _currentIndex = index),
        customItems: [
          AppBottomNavItem(
            icon: Icons.point_of_sale_rounded,
            label: 'Quầy thu ngân',
            badgeCount: _billReqCount,
          ),
          AppBottomNavItem(
            icon: Icons.grid_view_rounded,
            label: AppLocalizations.of(context).translate('tables'),
          ),
          AppBottomNavItem(
            icon: Icons.person_rounded,
            label: AppLocalizations.of(context).translate('profile'),
          ),
        ],
      ),
    );
  }
}
