import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:doanquanlyquananai_mobileapp/core/network/realtime_resync_helper.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/services/auth_service.dart';
import 'package:doanquanlyquananai_mobileapp/screens/profile_screen.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_colors.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_theme.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_haptics.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order_item.dart';
import 'package:doanquanlyquananai_mobileapp/services/order_service.dart';
import 'package:doanquanlyquananai_mobileapp/models/branch/branch.dart';
import 'package:doanquanlyquananai_mobileapp/services/branch_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/slow_dish_service.dart';
import 'package:doanquanlyquananai_mobileapp/config/constants.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  KdsScreen — Kitchen Display System
//  Phong cách: Kanban ticket cards sáng sủa, đồng bộ Theme toàn ứng dụng,
//  hỗ trợ chuyển chi nhánh và BÁO LÊN TỪNG MÓN RIÊNG LẺ.
// ─────────────────────────────────────────────────────────────────────────────
class KdsScreen extends StatefulWidget {
  const KdsScreen({super.key});

  /// Tính chuỗi đồng hồ chờ chuẩn UTC cho vé bếp (`mm:ss` dưới 60 phút, `Hh mm` từ 60 phút trở lên).
  /// Đảm bảo bàn mới mở luôn chạy từ `00:00`, không bao giờ nhảy số lệch +07:00 hoặc số giả.
  static String formatElapsedTimer(DateTime openedAt, {DateTime? now}) {
    final ref = (now ?? DateTime.now()).toUtc();
    final start = openedAt.toUtc();
    var diff = ref.difference(start);
    if (diff.isNegative) diff = Duration.zero;
    final totalSeconds = diff.inSeconds;
    final hours = totalSeconds ~/ 3600;
    final mins = (totalSeconds % 3600) ~/ 60;
    final secs = totalSeconds % 60;
    if (hours > 0) {
      return '${hours}h ${mins.toString().padLeft(2, '0')}p';
    }
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  @override
  State<KdsScreen> createState() => _KdsScreenState();
}

class _KdsScreenState extends State<KdsScreen> with TickerProviderStateMixin {
  final OrderService _orderService = OrderService();
  List<OrderModel> _openOrders = [];
  bool _isLoading = true;
  String _error = '';

  List<Branch> _branches = [];
  int? _selectedBranchId;

  // Quản lý trạng thái món ăn: _doneItems (ItemStatus >= 2), _cookingItems (ItemStatus == 1)
  final Map<int, Set<int>> _doneItems = {};
  final Map<int, Set<int>> _cookingItems = {};
  // Quản lý các đơn hàng đã nấu xong toàn bộ
  final Set<int> _readyOrders = {};
  // Highlight đơn hàng mới xuất hiện
  final Set<int> _newOrderIds = {};

  Timer? _refreshTimer;
  Timer? _clockTimer;
  late final AnimationController _pulseCtrl;
  RealtimeChannel? _kdsChannel;
  late final RealtimeResyncHelper _resyncHelper;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);

    _resyncHelper = RealtimeResyncHelper(
      onResync: () => _loadOrders(silent: true),
    )..start();

    _initBranchesAndOrders();
    _setupRealtime();

    // Tự động làm mới dữ liệu sau mỗi 30s
    _refreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      _loadOrders(silent: true);
    });
    // Nhịp đồng hồ mỗi 1s để đếm mm:ss mượt và chuẩn UTC
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _openOrders.isNotEmpty) setState(() {});
    });
  }

  Future<void> _initBranchesAndOrders() async {
    final user = context.read<AuthService>().currentUser;
    final res = await BranchService().getBranches();
    if (res.isSuccess && res.data != null && res.data!.isNotEmpty) {
      if (mounted) {
        setState(() {
          _branches = res.data!;
        });
      }
    }

    if (user?.branchId != null) {
      _selectedBranchId = user!.branchId;
    } else if (_branches.isNotEmpty) {
      _selectedBranchId = _branches.first.branchId;
    }

    _loadOrders();
  }

  void _setupRealtime() {
    try {
      final supabase = Supabase.instance.client;
      _kdsChannel = supabase.channel('public:kds_realtime_channel')
        ..onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'Orders',
          callback: (_) => _loadOrders(silent: true),
        )
        ..onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'OrderItems',
          callback: (_) => _loadOrders(silent: true),
        )
        ..subscribe((status, _) => _resyncHelper.onChannelSubscribeStatus(status));
    } catch (_) {}
  }

  @override
  void dispose() {
    _resyncHelper.dispose();
    _refreshTimer?.cancel();
    _clockTimer?.cancel();
    _kdsChannel?.unsubscribe();
    _pulseCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadOrders({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _isLoading = true;
        _error = '';
      });
    }
    try {
      final result = await _orderService.getOrders(
        status: 0,
        branchId: _selectedBranchId,
        pageSize: 50,
      );

      if (!mounted) return;
      if (result.isSuccess) {
        final rawOrders = result.data ?? [];
        // Loại bỏ vé chỉ có khoản phụ thu hư hại tài sản ([DAMAGE_FEE]), giữ vé có món ăn thật sự
        final newOrders = rawOrders.where((o) {
          return o.items.any((i) => !i.isDeleted && !i.isDamageFee);
        }).toList();

        // Nhận diện đơn mới và khôi phục trạng thái món đã xong từ database
        final existingIds = _openOrders.map((o) => o.orderId).toSet();
        for (final o in newOrders) {
          if (!existingIds.contains(o.orderId)) {
            _newOrderIds.add(o.orderId);
            Future.delayed(const Duration(seconds: 8), () {
              if (mounted) setState(() => _newOrderIds.remove(o.orderId));
            });
          }

          // Phục hồi trạng thái từng món ăn dựa vào ItemStatus hoặc tag [COOKING]/[DONE]
          _doneItems[o.orderId] = {};
          _cookingItems[o.orderId] = {};
          for (final item in o.items) {
            if (item.isDeleted || item.isDamageFee) continue;
            final st = item.effectiveItemStatus;
            if (st >= 2) {
              _doneItems[o.orderId]!.add(item.orderItemId);
            } else if (st == 1) {
              _cookingItems[o.orderId]!.add(item.orderItemId);
            }
          }

          // Phục hồi cờ toàn bộ đơn sẵn sàng
          if (AiTracker.isKitchenReady(o.note) || _allItemsDone(o)) {
            _readyOrders.add(o.orderId);
          } else {
            _readyOrders.remove(o.orderId);
          }
        }

        // Ưu tiên vé có món [URGE] (hối bếp) hoặc quá SLA lên đầu danh sách KDS
        int priorityScore(OrderModel o) {
          if (_readyOrders.contains(o.orderId)) return -1000;
          final active = o.items.where((i) => !i.isDeleted && !i.isDamageFee);
          final hasUrge = active.any((i) => !i.isDone && i.isUrged);
          final maxOverdue = active.fold<int>(0, (m, i) {
            final sla = SlowDishService.evaluateItemSla(
              i,
              orderOpenedAt: o.openedAt,
            );
            return sla.overdueMinutes > m ? sla.overdueMinutes : m;
          });
          return (hasUrge ? 500 : 0) + maxOverdue;
        }

        newOrders.sort((a, b) {
          final cmp = priorityScore(b).compareTo(priorityScore(a));
          if (cmp != 0) return cmp;
          return a.openedAt.compareTo(b.openedAt);
        });

        setState(() {
          _openOrders = newOrders;
          _isLoading = false;
        });
      } else {
        if (!silent) {
          setState(() => _error = result.error ?? 'Lỗi tải danh sách vé bếp');
        }
        if (silent) setState(() => _isLoading = false);
      }
    } catch (e) {
      if (mounted && !silent) {
        setState(() {
          _error = 'Lỗi kết nối: $e';
          _isLoading = false;
        });
      }
    }
  }

  int _elapsedMinutes(OrderModel order) {
    final diff = DateTime.now()
        .toUtc()
        .difference(order.openedAt.toUtc())
        .inMinutes;
    return diff < 0 ? 0 : diff;
  }

  Color _timerColor(int minutes) {
    if (minutes < 10) return const Color(0xFF16A34A); // Xanh lá
    if (minutes < 20) return const Color(0xFFD97706); // Vàng cam
    return AppColors.error; // Đỏ khẩn cấp
  }

  bool _allItemsDone(OrderModel order) {
    final active = order.items
        .where((i) => !i.isDeleted && !i.isDamageFee)
        .toList();
    if (active.isEmpty) return false;
    final done = _doneItems[order.orderId] ?? {};
    return active.every((i) => done.contains(i.orderItemId));
  }

  /// Bắt đầu chế biến từng món (0 -> 1)
  Future<void> _startCookingItem(OrderModel order, OrderItem item) async {
    AppHaptics.selection();
    final orderId = order.orderId;
    final orderItemId = item.orderItemId;

    setState(() {
      _cookingItems.putIfAbsent(orderId, () => {});
      _cookingItems[orderId]!.add(orderItemId);
      _doneItems[orderId]?.remove(orderItemId);
      _readyOrders.remove(orderId);
    });

    try {
      final updatedItemNote = AiTracker.setItemCooking(item.note, true);
      await _orderService.updateOrderItemStatus(
        orderItemId: orderItemId,
        itemStatus: 1,
        updatedNote: updatedItemNote,
      );
    } catch (_) {}
  }

  /// Bếp báo hết món / nguyên liệu ([KDS_OOS] -> không phạt Phục vụ)
  Future<void> _reportOutOfStock(OrderModel order, OrderItem item) async {
    final reasonCtrl = TextEditingController(text: 'Hết nguyên liệu');
    bool markUnavailable = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.no_food_rounded, color: AppColors.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Báo hết món: ${item.itemName}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Món sẽ được gỡ khỏi bàn & gửi thông báo cho Phục vụ mà không tính điểm hủy cho nhân viên.',
                style: TextStyle(fontSize: 12, color: Colors.black54),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: reasonCtrl,
                decoration: const InputDecoration(
                  labelText: 'Lý do hết món',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: markUnavailable,
                onChanged: (v) =>
                    setDialogState(() => markUnavailable = v ?? false),
                title: const Text(
                  'Tạm ẩn món này khỏi thực đơn',
                  style: TextStyle(fontSize: 13),
                ),
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(backgroundColor: AppColors.error),
              child: const Text('Xác nhận hết món'),
            ),
          ],
        ),
      ),
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();

    if (confirmed != true || !mounted) return;
    final accountId = context.read<AuthService>().currentUser?.accountId ?? 0;
    final res = await _orderService.cancelItemByKitchen(
      orderId: order.orderId,
      item: item,
      accountId: accountId,
      reason: reason.isEmpty ? 'Hết nguyên liệu' : reason,
      markMenuUnavailable: markUnavailable,
    );
    if (!mounted) return;
    res.fold(
      onSuccess: (_) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Đã báo hết "${item.itemName}" (${order.tableName}) — đã gửi cảnh báo tới Phục vụ.',
            ),
            backgroundColor: const Color(0xFFD97706),
          ),
        );
        _loadOrders(silent: true);
      },
      onFailure: (err) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(err), backgroundColor: AppColors.error),
        );
      },
    );
  }

  /// Báo lên từng món ăn riêng lẻ (ngay khi chế biến xong món đó)
  Future<void> _toggleItemReady(OrderModel order, OrderItem item) async {
    AppHaptics.selection();
    final orderId = order.orderId;
    final orderItemId = item.orderItemId;

    _doneItems.putIfAbsent(orderId, () => {});
    final isAlreadyDone = _doneItems[orderId]!.contains(orderItemId);
    final newDoneState = !isAlreadyDone;

    setState(() {
      if (newDoneState) {
        _doneItems[orderId]!.add(orderItemId);
        _cookingItems[orderId]?.remove(orderItemId);
      } else {
        _doneItems[orderId]!.remove(orderItemId);
        _readyOrders.remove(orderId);
      }
    });

    try {
      // 1. Cập nhật ItemStatus = 2 (hoặc 0) & tag [DONE] vào OrderItems trên Supabase
      final updatedItemNote = AiTracker.setItemDone(item.note, newDoneState);
      await _orderService.updateOrderItemStatus(
        orderItemId: orderItemId,
        itemStatus: newDoneState ? 2 : 0,
        updatedNote: updatedItemNote,
        isUrged: newDoneState ? false : null,
      );

      if (mounted) {
        if (newDoneState) {
          AppHaptics.success();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Row(
                children: [
                  const Icon(
                    Icons.soup_kitchen_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '🍲 Bếp báo ra món: [${item.itemName}] cho ${order.tableName} đã xong!',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              backgroundColor: const Color(0xFF16A34A),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              duration: const Duration(seconds: 3),
            ),
          );

          // Nếu tất cả các món trong vé đều đã được lên, tự động cập nhật tag [KDS_READY] cho đơn
          if (_allItemsDone(order)) {
            await _markOrderReady(orderId, notify: false);
          }
        }
      }
    } catch (_) {}
  }

  /// Đánh dấu toàn bộ đơn hàng hoàn tất
  Future<void> _markOrderReady(int orderId, {bool notify = true}) async {
    AppHaptics.success();
    setState(() {
      _readyOrders.add(orderId);
      final currentOrder = _openOrders.firstWhere(
        (o) => o.orderId == orderId,
        orElse: () => _openOrders.first,
      );
      _doneItems.putIfAbsent(orderId, () => {});
      for (final item in currentOrder.items) {
        _doneItems[orderId]!.add(item.orderItemId);
      }
    });

    try {
      final currentOrder = _openOrders.firstWhere((o) => o.orderId == orderId);

      // Đánh dấu tất cả items là [DONE] (ItemStatus = 2) trên database
      for (final item in currentOrder.items) {
        if (!item.isDeleted && !item.isDamageFee && !item.isDone) {
          final updatedItemNote = AiTracker.setItemDone(item.note, true);
          await _orderService.updateOrderItemStatus(
            orderItemId: item.orderItemId,
            itemStatus: 2,
            updatedNote: updatedItemNote,
            isUrged: false,
          );
        }
      }

      // Đánh dấu đơn hàng là [KDS_READY] trên bản Note mới nhất để không ghi đè [BILL_REQ]/[AI:...]
      await _orderService.patchOrderNote(orderId, kitchenReady: true);
    } catch (_) {}

    if (notify && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(
                Icons.check_circle_rounded,
                color: Colors.white,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Toàn bộ Đơn #$orderId đã hoàn thành — Đã báo cho Phục vụ!',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          backgroundColor: const Color(0xFF16A34A),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  Future<void> _undoReady(int orderId) async {
    AppHaptics.light();
    setState(() => _readyOrders.remove(orderId));
    try {
      await _orderService.patchOrderNote(orderId, kitchenReady: false);
    } catch (_) {}
  }

  Widget _buildBranchSelector() {
    final user = context.read<AuthService>().currentUser;
    final canSwitch = user?.role == AppConstants.roleOwner;

    final branchName = _branches
        .firstWhere(
          (b) => b.branchId == _selectedBranchId,
          orElse: () => _branches.isNotEmpty
              ? _branches.first
              : Branch(
                  branchId: 1,
                  name: 'Chi nhánh 1',
                  address: '',
                  phone: '',
                  isActive: true,
                ),
        )
        .name;

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outlineVariant.withAlpha(70)),
        boxShadow: AppTheme.shadowLevel1,
      ),
      child: Row(
        children: [
          const Icon(
            Icons.storefront_rounded,
            color: AppColors.primary,
            size: 20,
          ),
          const SizedBox(width: 8),
          const Text(
            'Khu vực bếp:',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13,
              color: Colors.black87,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: canSwitch
                ? DropdownButtonHideUnderline(
                    child: DropdownButton<int?>(
                      value: _selectedBranchId,
                      isExpanded: true,
                      hint: const Text('Chọn chi nhánh'),
                      items: [
                        ..._branches.map(
                          (b) => DropdownMenuItem<int?>(
                            value: b.branchId,
                            child: Text(
                              b.name,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Colors.black87,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        const DropdownMenuItem<int?>(
                          value: null,
                          child: Text(
                            'Tất cả chi nhánh',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: AppColors.primary,
                            ),
                          ),
                        ),
                      ],
                      onChanged: (val) {
                        AppHaptics.selection();
                        setState(() => _selectedBranchId = val);
                        _loadOrders();
                      },
                    ),
                  )
                : Text(
                    branchName,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.primary,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Sắp xếp: Đơn đang chờ lên trước (ưu tiên đơn chờ lâu nhất), đơn đã xong ghim ở dưới
    final pending =
        _openOrders.where((o) => !_readyOrders.contains(o.orderId)).toList()
          ..sort((a, b) => _elapsedMinutes(b).compareTo(_elapsedMinutes(a)));
    final ready = _openOrders
        .where((o) => _readyOrders.contains(o.orderId))
        .toList();
    final sorted = [...pending, ...ready];

    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: _buildAppBar(context, sorted.length, pending.length),
      body: Column(
        children: [
          _buildBranchSelector(),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadOrders,
              color: AppColors.primary,
              child: _isLoading
                  ? _buildLoadingGrid()
                  : _error.isNotEmpty
                  ? _buildError()
                  : sorted.isEmpty
                  ? _buildEmpty()
                  : _buildKanban(sorted),
            ),
          ),
        ],
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(
    BuildContext context,
    int total,
    int pending,
  ) {
    final canPop = Navigator.canPop(context);

    return AppBar(
      backgroundColor: AppColors.surfaceContainerLowest,
      foregroundColor: Colors.black87,
      elevation: 0.5,
      automaticallyImplyLeading: false,
      leading: canPop
          ? IconButton(
              icon: const Icon(Icons.arrow_back_rounded, color: Colors.black87),
              onPressed: () => Navigator.maybePop(context),
            )
          : null,
      titleSpacing: 8,
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
              color: AppColors.primary.withAlpha(25),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(
              Icons.soup_kitchen_rounded,
              color: AppColors.primary,
              size: 18,
            ),
          ),
          const SizedBox(width: 6),
          const Flexible(
            child: Text(
              'Bếp — KDS',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 18,
                color: Colors.black87,
              ),
            ),
          ),
        ],
      ),
      actions: [
        // Badge đếm số đơn đang chờ nấu
        if (pending > 0)
          AnimatedBuilder(
            animation: _pulseCtrl,
            builder: (_, child) => Container(
              margin: const EdgeInsets.only(right: 6),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
              decoration: BoxDecoration(
                color: Color.lerp(
                  const Color(0xFFFEE2E2),
                  const Color(0xFFFECACA),
                  _pulseCtrl.value,
                ),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: const Color(0xFFFCA5A5)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.local_fire_department_rounded,
                    color: Color(0xFFDC2626),
                    size: 15,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '$pending',
                    style: const TextStyle(
                      color: Color(0xFFDC2626),
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          ),

        IconButton(
          icon: const Icon(Icons.refresh_rounded, color: Colors.black87),
          tooltip: 'Làm mới',
          onPressed: () => _loadOrders(),
        ),

        if (!canPop) ...[
          IconButton(
            icon: const Icon(
              Icons.account_circle_rounded,
              color: Colors.black87,
            ),
            tooltip: 'Hồ sơ nhân viên bếp',
            onPressed: () {
              showModalBottomSheet(
                context: context,
                isScrollControlled: true,
                backgroundColor: Colors.transparent,
                builder: (_) => Container(
                  height: MediaQuery.of(context).size.height * 0.85,
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(24),
                    ),
                  ),
                  child: const ClipRRect(
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(24),
                    ),
                    child: ProfileScreen(),
                  ),
                ),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.logout_rounded, color: Colors.black54),
            tooltip: 'Đăng xuất',
            onPressed: () async {
              final confirm = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  title: const Text('Xác nhận đăng xuất'),
                  content: const Text(
                    'Bạn có chắc muốn đăng xuất khỏi màn hình Bếp KDS?',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Hủy'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.error,
                      ),
                      child: const Text('Đăng xuất'),
                    ),
                  ],
                ),
              );
              if (confirm == true && context.mounted) {
                await context.read<AuthService>().logout();
                if (context.mounted) {
                  Navigator.pushNamedAndRemoveUntil(
                    context,
                    '/login',
                    (route) => false,
                  );
                }
              }
            },
          ),
        ],
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _buildKanban(List<OrderModel> orders) {
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount: orders.length,
      itemBuilder: (context, index) {
        final order = orders[index];
        return _KdsTicketCard(
          order: order,
          isNew: _newOrderIds.contains(order.orderId),
          isReady: _readyOrders.contains(order.orderId),
          doneItemIds: _doneItems[order.orderId] ?? {},
          cookingItemIds: _cookingItems[order.orderId] ?? {},
          elapsed: _elapsedMinutes(order),
          timerColor: _timerColor(_elapsedMinutes(order)),
          allDone: _allItemsDone(order),
          onStartCookingItem: (item) => _startCookingItem(order, item),
          onToggleItemReady: (item) => _toggleItemReady(order, item),
          onOutOfStockItem: (item) => _reportOutOfStock(order, item),
          onMarkOrderReady: () => _markOrderReady(order.orderId),
          onUndoReady: () => _undoReady(order.orderId),
          pulseAnimation: _pulseCtrl,
        );
      },
    );
  }

  Widget _buildLoadingGrid() {
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      itemCount: 3,
      itemBuilder: (_, i) => _buildSkeletonCard(),
    );
  }

  Widget _buildSkeletonCard() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      height: 180,
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.outlineVariant.withAlpha(50)),
      ),
      child: const Center(
        child: CircularProgressIndicator(
          color: AppColors.primary,
          strokeWidth: 2,
        ),
      ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.wifi_off_rounded, color: Colors.grey, size: 60),
          const SizedBox(height: 16),
          Text(
            _error,
            style: const TextStyle(color: Colors.black54, fontSize: 14),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          ElevatedButton.icon(
            onPressed: _loadOrders,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Thử lại'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmpty() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: AppColors.primary.withAlpha(20),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.restaurant_rounded,
              size: 56,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'Hiện tại bếp đang rảnh!',
            style: TextStyle(
              color: Colors.black87,
              fontSize: 18,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Chưa có đơn món ăn nào được gửi xuống bếp.',
            style: TextStyle(color: Colors.grey, fontSize: 13),
          ),
          const SizedBox(height: 20),
          OutlinedButton.icon(
            onPressed: _loadOrders,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Làm mới danh sách'),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  _KdsTicketCard — Thẻ vé Order hiển thị rõ ràng, sáng sủa, đồng bộ Theme
// ─────────────────────────────────────────────────────────────────────────────
class _KdsTicketCard extends StatelessWidget {
  final OrderModel order;
  final bool isNew;
  final bool isReady;
  final Set<int> doneItemIds;
  final Set<int> cookingItemIds;
  final int elapsed;
  final Color timerColor;
  final bool allDone;
  final void Function(OrderItem item) onStartCookingItem;
  final void Function(OrderItem item) onToggleItemReady;
  final void Function(OrderItem item) onOutOfStockItem;
  final VoidCallback onMarkOrderReady;
  final VoidCallback onUndoReady;
  final AnimationController pulseAnimation;

  const _KdsTicketCard({
    required this.order,
    required this.isNew,
    required this.isReady,
    required this.doneItemIds,
    required this.cookingItemIds,
    required this.elapsed,
    required this.timerColor,
    required this.allDone,
    required this.onStartCookingItem,
    required this.onToggleItemReady,
    required this.onOutOfStockItem,
    required this.onMarkOrderReady,
    required this.onUndoReady,
    required this.pulseAnimation,
  });

  String _formatTime(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final activeItems = order.items
        .where((i) => !i.isDeleted && !i.isDamageFee)
        .toList();
    final completedCount = activeItems
        .where((i) => doneItemIds.contains(i.orderItemId))
        .length;

    Color cardBorder = isReady
        ? const Color(0xFF16A34A)
        : isNew
        ? AppColors.primary
        : AppColors.outlineVariant.withAlpha(70);

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: cardBorder,
          width: isReady || isNew ? 1.8 : 1,
        ),
        boxShadow: AppTheme.shadowLevel1,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Header vé Order ──────────────────────────────────────────────
          _buildHeader(activeItems.length, completedCount),

          // ── Ghi chú chung của đơn ────────────────────────────────────────
          Builder(
            builder: (context) {
              final cleanNote = AiTracker.cleanDisplayNote(order.note);
              if (cleanNote.isEmpty) return const SizedBox.shrink();
              return Container(
                margin: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF3C7),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFFDE68A)),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.sticky_note_2_outlined,
                      color: Color(0xFFD97706),
                      size: 15,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Ghi chú bàn: $cleanNote',
                        style: const TextStyle(
                          color: Color(0xFF92400E),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),

          const Divider(height: 1, thickness: 1, color: Color(0xFFF1F5F9)),

          // ── Danh sách từng món ăn (Có SLA + Báo lên món độc lập) ───────────
          ...activeItems.map((item) {
            final isItemDone = doneItemIds.contains(item.orderItemId);
            final isItemCooking =
                !isItemDone && cookingItemIds.contains(item.orderItemId);
            final sla = SlowDishService.evaluateItemSla(
              item,
              orderOpenedAt: order.openedAt,
            );
            return _KdsItemRow(
              item: item,
              isDone: isItemDone,
              isCooking: isItemCooking,
              sla: sla,
              onStartCooking: () => onStartCookingItem(item),
              onToggleReady: () => onToggleItemReady(item),
              onOutOfStock: () => onOutOfStockItem(item),
            );
          }),

          const Divider(height: 1, thickness: 1, color: Color(0xFFF1F5F9)),

          // ── Footer: Tiến độ & nút hoàn tất vé ───────────────────────────
          _buildFooter(activeItems),
        ],
      ),
    );
  }

  Widget _buildHeader(int totalItems, int completedCount) {
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          // Mã đơn badge & Tên bàn nổi bật (High Contrast Chef View)
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: isReady
                    ? const Color(0xFFDCFCE7)
                    : const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.table_restaurant_rounded,
                    color: isReady ? const Color(0xFF15803D) : Colors.white,
                    size: 17,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      order.tableName.toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isReady ? const Color(0xFF15803D) : Colors.white,
                        fontWeight: FontWeight.w900,
                        fontSize: 16,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),

          // ID đơn
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              color: AppColors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              '#${order.orderId}',
              style: TextStyle(
                color: AppColors.onSurfaceVariant,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(width: 8),

          // Thông tin phục vụ & thời gian
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (isNew) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text(
                      'VÉ MỚI',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                ],
                Text(
                  '${order.staffName.isNotEmpty ? order.staffName : "Phục vụ"} · ${_formatTime(order.openedAt)}',
                  style: const TextStyle(
                    color: Colors.grey,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),

          // Timer đếm giờ chờ
          AnimatedBuilder(
            animation: pulseAnimation,
            builder: (_, child) {
              final isUrgent = elapsed >= 15 && !isReady;
              final bgColor = isReady
                  ? const Color(0xFFDCFCE7)
                  : (isUrgent
                        ? Color.lerp(
                            const Color(0xFFFEE2E2),
                            const Color(0xFFFECACA),
                            pulseAnimation.value,
                          )!
                        : (elapsed >= 8
                              ? const Color(0xFFFEF3C7)
                              : const Color(0xFFE0F2FE)));
              final fgColor = isReady
                  ? const Color(0xFF15803D)
                  : (isUrgent
                        ? const Color(0xFFB91C1C)
                        : (elapsed >= 8
                              ? const Color(0xFFB45309)
                              : const Color(0xFF0369A1)));

              return Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: bgColor,
                  borderRadius: BorderRadius.circular(20),
                  border: isUrgent
                      ? Border.all(color: const Color(0xFFEF4444), width: 1.5)
                      : null,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isReady
                          ? Icons.check_circle_rounded
                          : (isUrgent
                                ? Icons.local_fire_department_rounded
                                : Icons.timer_outlined),
                      color: fgColor,
                      size: 16,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      isReady
                          ? 'Đã xong'
                          : KdsScreen.formatElapsedTimer(order.openedAt),
                      style: TextStyle(
                        color: fgColor,
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(List<OrderItem> activeItems) {
    final doneCount = activeItems
        .where((i) => doneItemIds.contains(i.orderItemId))
        .length;
    final progress = activeItems.isEmpty ? 0.0 : doneCount / activeItems.length;

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          // Thanh tiến độ món ăn đã lên
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Tiến độ chế biến: $doneCount/${activeItems.length} món',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.black54,
                  ),
                ),
              ),
              Text(
                '${(progress * 100).toInt()}%',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: progress == 1.0
                      ? const Color(0xFF16A34A)
                      : AppColors.primary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: progress,
              backgroundColor: const Color(0xFFE2E8F0),
              valueColor: AlwaysStoppedAnimation<Color>(
                progress == 1.0 ? const Color(0xFF16A34A) : AppColors.primary,
              ),
              minHeight: 6,
            ),
          ),
          const SizedBox(height: 12),

          // Nút thao tác hoàn tất hoặc hoàn tác vé (Chuẩn 48dp Touch Target)
          Row(
            children: [
              if (isReady) ...[
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      AppHaptics.medium();
                      onUndoReady();
                    },
                    icon: const Icon(Icons.undo_rounded, size: 18),
                    label: const Text(
                      'Hoàn tác vé bếp',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.black87,
                      side: const BorderSide(
                        color: Color(0xFF94A3B8),
                        width: 1.5,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                ),
              ] else ...[
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () {
                      AppHaptics.heavy();
                      onMarkOrderReady();
                    },
                    icon: const Icon(Icons.done_all_rounded, size: 20),
                    label: Text(
                      allDone
                          ? 'Xác nhận toàn bộ vé đã xong'
                          : 'Lên toàn bộ các món & Báo Phục vụ',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: allDone
                          ? const Color(0xFF16A34A)
                          : AppColors.primary,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      elevation: 0,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  _KdsItemRow — Từng dòng món ăn: BÁO RA MÓN ĐỘC LẬP TỪNG MÓN (≥48dp Touch Target)
// ─────────────────────────────────────────────────────────────────────────────
class _KdsItemRow extends StatelessWidget {
  final OrderItem item;
  final bool isDone;
  final bool isCooking;
  final DishSlaInfo sla;
  final VoidCallback onStartCooking;
  final VoidCallback onToggleReady;
  final VoidCallback onOutOfStock;

  const _KdsItemRow({
    required this.item,
    required this.isDone,
    required this.isCooking,
    required this.sla,
    required this.onStartCooking,
    required this.onToggleReady,
    required this.onOutOfStock,
  });

  @override
  Widget build(BuildContext context) {
    final cleanItemNote = AiTracker.cleanDisplayNote(item.note);
    final isUrged = !isDone && item.isUrged;
    final slaColor = sla.isOverdue
        ? AppColors.error
        : (sla.status == DishSlaStatus.warning
            ? const Color(0xFFD97706)
            : const Color(0xFF0369A1));

    return InkWell(
      onTap: () {
        AppHaptics.medium();
        onToggleReady();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        color: isDone ? const Color(0xFFF8FAFC) : Colors.white,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // Số lượng món ăn (High contrast & bold)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: isDone
                    ? const Color(0xFFE2E8F0)
                    : AppColors.primary.withAlpha(25),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: isDone
                      ? const Color(0xFFCBD5E1)
                      : AppColors.primary.withAlpha(70),
                ),
              ),
              child: Text(
                '${item.quantity}x',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 15,
                  color: isDone ? Colors.grey[600] : AppColors.primary,
                ),
              ),
            ),
            const SizedBox(width: 12),

            // Tên món + Ghi chú món ăn
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (item.emoji != null && item.emoji!.isNotEmpty) ...[
                        Text(item.emoji!, style: const TextStyle(fontSize: 18)),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Text(
                          item.itemName,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: isDone
                                ? FontWeight.w500
                                : FontWeight.w800,
                            color: isDone
                                ? Colors.grey
                                : const Color(0xFF0F172A),
                            decoration: isDone
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (!isDone) ...[
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: slaColor.withAlpha(22),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            sla.isOverdue
                                ? 'Trễ +${sla.overdueMinutes}p (SLA ${sla.targetMinutes}p)'
                                : '${sla.elapsedMinutes}p / SLA ${sla.targetMinutes}p',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: slaColor,
                            ),
                          ),
                        ),
                        if (isCooking)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFEF3C7),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: const Color(0xFFF59E0B),
                              ),
                            ),
                            child: const Text(
                              '👨‍🍳 Đang nấu',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFFB45309),
                              ),
                            ),
                          ),
                        if (isUrged)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.deepOrange,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              '🔥 HỐI BẾP',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                  if (cleanItemNote.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFEF3C7),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: const Color(0xFFFDE68A)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.sticky_note_2_rounded,
                            size: 13,
                            color: Color(0xFFB45309),
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              cleanItemNote,
                              style: const TextStyle(
                                fontSize: 12,
                                color: Color(0xFF92400E),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),

            // NÚT BÁO LÊN MÓN RIÊNG LẺ (Chuẩn 44-48dp height)
            if (isDone) ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFDCFCE7),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color(0xFF86EFAC),
                    width: 1.5,
                  ),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.check_circle_rounded,
                      color: Color(0xFF15803D),
                      size: 18,
                    ),
                    SizedBox(width: 6),
                    Text(
                      'Đã lên món',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF15803D),
                      ),
                    ),
                  ],
                ),
              ),
            ] else ...[
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!isCooking) ...[
                        OutlinedButton(
                          onPressed: onStartCooking,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFFB45309),
                            side: const BorderSide(color: Color(0xFFF59E0B)),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            minimumSize: const Size(0, 38),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          child: const Text(
                            'Nấu',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      FilledButton.icon(
                        onPressed: () {
                          AppHaptics.heavy();
                          onToggleReady();
                        },
                        icon: const Icon(Icons.soup_kitchen_rounded, size: 16),
                        label: Text(
                          isCooking ? 'Báo lên món' : 'Xong',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          minimumSize: const Size(0, 38),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                          elevation: 0,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  InkWell(
                    onTap: onOutOfStock,
                    borderRadius: BorderRadius.circular(6),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                      child: Text(
                        'Báo hết món',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: AppColors.error,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
