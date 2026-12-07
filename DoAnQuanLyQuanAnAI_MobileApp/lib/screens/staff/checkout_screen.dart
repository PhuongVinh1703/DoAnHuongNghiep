import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:doanquanlyquananai_mobileapp/config/constants.dart';
import 'package:doanquanlyquananai_mobileapp/core/constants/app_colors.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/money_formatter.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/checkout_calculator.dart';
import 'package:doanquanlyquananai_mobileapp/services/asset_damage_service.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_haptics.dart';
import 'package:doanquanlyquananai_mobileapp/core/storage/secure_storage.dart';
import 'package:doanquanlyquananai_mobileapp/models/customer/customer.dart';
import 'package:doanquanlyquananai_mobileapp/models/customer/voucher.dart';
import 'package:doanquanlyquananai_mobileapp/models/order/order.dart';
import 'package:doanquanlyquananai_mobileapp/services/cart_provider.dart';
import 'package:doanquanlyquananai_mobileapp/services/customer_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/invoice_service.dart';
import 'package:doanquanlyquananai_mobileapp/services/order_provider.dart';
import 'package:doanquanlyquananai_mobileapp/services/discount_service.dart';
import 'package:doanquanlyquananai_mobileapp/models/discount/discount_campaign.dart';
import 'package:doanquanlyquananai_mobileapp/models/menu/menu_item.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/app_button.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/app_snackbar.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/loading_overlay.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/money_text.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/order/order_item_tile.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/order/qr_payment_dialog.dart';
import 'invoice_success_screen.dart';
import 'customer_lookup_screen.dart';
import 'customer_register_screen.dart';

class CheckoutScreen extends StatefulWidget {
  final OrderModel order;
  const CheckoutScreen({super.key, required this.order});

  @override
  State<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends State<CheckoutScreen> {
  final _phoneCtrl = TextEditingController();
  final _voucherCtrl = TextEditingController();
  final _customerSvc = CustomerService();
  final _invoiceSvc = InvoiceService();
  final _discountSvc = DiscountService();

  int _paymentMethod = 2; // QR default
  Customer? _customer;
  Voucher? _voucher;
  DiscountCampaign? _campaign;
  bool _isLoading = false;
  bool _isFindingCustomer = false;
  bool _isValidatingVoucher = false;

  @override
  void initState() {
    super.initState();
    final autoPhone = AiTracker.extractCustomerPhone(widget.order.note);
    if (autoPhone != null && autoPhone.isNotEmpty) {
      _phoneCtrl.text = autoPhone;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _findCustomer();
      });
    }
  }

  static const double _vat = 8.0;

  double get _slaCompPct => widget.order.slaCompPercent;

  double get _foodSubtotal => widget.order.foodSubtotal;
  double get _damageFeeTotal => widget.order.damageFeeTotal;

  CheckoutBreakdown get _breakdown {
    final manualPct = _voucher != null
        ? _voucher!.discountAmount
        : (_campaign != null ? _campaign!.discountValue : 0.0);
    return CheckoutCalculator.calculate(
      foodSubtotal: _foodSubtotal,
      damageFeeTotal: _damageFeeTotal,
      voucherOrCampaignPercent: manualPct,
      maxCampaignDiscount: _campaign?.maxDiscountAmount,
      slaCompPercent: _slaCompPct,
      vatPercent: _vat,
    );
  }

  double get _discount => _breakdown.totalDiscountAmount;
  double get _vatAmount => _breakdown.vatAmount;
  double get _total => _breakdown.totalAmount;

  void _updateSelectedCustomer(Customer? nextCustomer) {
    final prevId = _customer?.customerId;
    final nextId = nextCustomer?.customerId;
    setState(() {
      _customer = nextCustomer;
      if (prevId != nextId && _voucher != null) {
        // Hủy voucher cá nhân của khách trước đó để tránh dùng chéo tài khoản
        _voucher = null;
      }
    });
  }

  @override
  void dispose() {
    _phoneCtrl.dispose();
    _voucherCtrl.dispose();
    super.dispose();
  }

  // ── Tìm khách theo SĐT ───────────────────────────────────────
  Future<void> _findCustomer() async {
    final phone = _phoneCtrl.text.trim();
    if (phone.isEmpty) return;
    setState(() => _isFindingCustomer = true);
    final result = await _customerSvc.findByPhone(phone);
    if (!mounted) return;
    setState(() => _isFindingCustomer = false);
    result.fold(
      onSuccess: (c) {
        _updateSelectedCustomer(c);
        if (c == null) {
          AppSnackbar.showWarning(
            context,
            'Không tìm thấy khách hàng. Có thể tạo mới.',
          );
        }
      },
      onFailure: (e) => AppSnackbar.showError(context, e),
    );
  }

  // ── Kiểm tra voucher ─────────────────────────────────────────
  Future<void> _validateVoucher() async {
    final code = _voucherCtrl.text.trim();
    if (code.isEmpty) return;
    setState(() => _isValidatingVoucher = true);

    final vResult = await _customerSvc.validateVoucher(
      code,
      _foodSubtotal,
      customerId: _customer?.customerId,
    );
    if (vResult.isSuccess && vResult.data != null) {
      if (!mounted) return;
      setState(() {
        _voucher = vResult.data;
        _campaign = null;
        _isValidatingVoucher = false;
      });
      AppSnackbar.showSuccess(
        context,
        'Áp dụng Voucher thành công! Giảm ${_voucher!.discountAmount.toInt()}%',
      );
      return;
    }

    final cResult = await _discountSvc.validateCampaign(code, _foodSubtotal);
    if (!mounted) return;
    setState(() => _isValidatingVoucher = false);

    if (cResult.isSuccess && cResult.data != null) {
      setState(() {
        _campaign = cResult.data;
        _voucher = null;
      });
      AppSnackbar.showSuccess(
        context,
        'Áp dụng Mã khuyến mãi thành công! Giảm ${_campaign!.discountValue.toInt()}%',
      );
      return;
    }

    setState(() {
      _voucher = null;
      _campaign = null;
    });
    final errMsg = (_customer == null && vResult.error != null && vResult.error!.contains('khách hàng sở hữu'))
        ? vResult.error!
        : (cResult.error ?? vResult.error ?? 'Mã không hợp lệ hoặc đã hết hạn.');
    AppSnackbar.showError(context, errMsg);
  }

  // ── Thanh toán ───────────────────────────────────────────────
  Future<void> _doCheckout() async {
    if (_isLoading || _isFindingCustomer) return;
    if (widget.order.items.isEmpty) {
      AppSnackbar.showError(context, 'Đơn hàng chưa có món nào.');
      return;
    }

    bool allowPendingDamage = false;
    final pendingReports = await AssetDamageService().getPendingReportsForOrder(
      widget.order.orderId,
    );
    if (!mounted) return;
    if (pendingReports.isNotEmpty) {
      final summary = pendingReports
          .map((r) => '• ${r.quantity}x ${r.assetName} (${MoneyFormatter.format(r.amount)})')
          .join('\n');
      final bypass = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text(
            'Có phiếu đổ vỡ chờ duyệt',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          content: Text(
            'Đơn hàng đang có ${pendingReports.length} báo cáo hư hại tài sản chưa được Quản lý phê duyệt:\n\n$summary\n\nVui lòng báo Quản lý duyệt trước để tính đúng phụ thu đền bù.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Đóng để Quản lý duyệt'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: TextButton.styleFrom(foregroundColor: AppColors.error),
              child: const Text('Vẫn thanh toán'),
            ),
          ],
        ),
      );
      if (bypass != true || !mounted) return;
      allowPendingDamage = true;
    }

    if (_paymentMethod == 2) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => QrPaymentDialog(
          amount: _total,
          orderId: widget.order.orderId.toString(),
        ),
      );
      if (confirmed != true) return;
    }

    if (!mounted || _isLoading) return;
    final orderProvider = context.read<OrderProvider>();
    orderProvider.markConfirmClicked();

    final accountId = await SecureStorage.getUserId();
    final parsedAccountId = accountId != null ? int.tryParse(accountId) : null;
    if (parsedAccountId == null) return;

    if (!mounted) return;
    setState(() => _isLoading = true);
    final result = await _invoiceSvc.checkout(
      orderId: widget.order.orderId,
      accountId: parsedAccountId,
      tableId: widget.order.tableId,
      paymentMethod: _paymentMethod,
      tracker: orderProvider.getAiTracker(),
      customerId: _customer?.customerId,
      voucherCode: _voucher?.voucherCode,
      discountCampaignCode: _campaign?.code,
      appliedDiscountPercent: _voucher != null
          ? _voucher!.discountAmount
          : (_campaign != null ? _campaign!.discountValue : 0.0),
      vatPercent: _vat,
      allowPendingDamage: allowPendingDamage,
    );
    if (!mounted) return;
    setState(() => _isLoading = false);

    result.fold(
      onSuccess: (resp) {
        AppHaptics.success();
        context.read<CartProvider>().clear();
        orderProvider.clearCurrentOrderAfterCheckout();
        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) =>
                InvoiceSuccessScreen(response: resp, customer: _customer),
          ),
        );
      },
      onFailure: (e) {
        AppHaptics.error();
        if (!mounted) return;
        AppSnackbar.showError(context, e);
      },
    );
  }

  // ── UI ───────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Thanh Toán Tại Quầy'),
        backgroundColor: Colors.white,
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
      ),
      body: LoadingOverlay(
        isLoading: _isLoading,
        message: 'Đang xử lý thanh toán...',
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _orderSummaryCard(),
              if (widget.order.items.isEmpty) ...[
                const SizedBox(height: 16),
                _card(
                  child: const Text(
                    'Đơn hàng chưa có món nào. Hãy quay lại bàn và thêm món trước khi thanh toán.',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                AppButtonWide(
                  label: 'Quay lại chọn món',
                  icon: Icons.arrow_back_rounded,
                  onPressed: () => Navigator.pop(context),
                ),
              ] else ...[
                const SizedBox(height: 16),
                _customerCard(),
                const SizedBox(height: 16),
                _voucherCard(),
                const SizedBox(height: 16),
                _paymentMethodCard(),
                const SizedBox(height: 16),
                _totalsCard(),
                const SizedBox(height: 24),
                AppButtonWide(
                  label: 'Xác Nhận Thanh Toán ${MoneyFormatter.format(_total)}',
                  onPressed: widget.order.items.isEmpty ? null : _doCheckout,
                  isLoading: _isLoading,
                ),
              ],
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionTitle(String title) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Text(
      title,
      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
    ),
  );

  Widget _card({required Widget child}) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      boxShadow: [
        BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 8),
      ],
    ),
    child: child,
  );

  Widget _orderSummaryCard() {
    final foodItems = widget.order.foodItems;
    final damageItems = widget.order.damageFeeItems;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle('📋 Đơn hàng — ${widget.order.tableName}'),
          ...foodItems.map((item) {
            final cleanNote = AiTracker.cleanDisplayNote(item.note);
            final cartItem = CartItem(
              menuItem: MenuItemModel(
                itemId: item.itemId,
                categoryId: 0,
                name: item.itemName,
                description: '',
                price: item.unitPrice,
                emoji: item.emoji ?? '🍽️',
                imagePath: item.imagePath,
                isAvailable: true,
                categoryName: '',
              ),
              quantity: item.quantity,
              note: cleanNote.isNotEmpty ? cleanNote : null,
            );
            return OrderItemTile(item: cartItem, isEditable: false);
          }),
          if (damageItems.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFFECACA)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '💥 Phụ thu hư hại / đổ vỡ (Không giảm giá & không tích điểm)',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppColors.error,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ...damageItems.map((item) {
                    final label = AiTracker.cleanDisplayNote(item.note);
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${label.isNotEmpty ? label : item.itemName} (x${item.quantity})',
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            MoneyFormatter.format(item.lineTotal),
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: AppColors.error,
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _showPreCheckoutBillDialog,
              icon: const Icon(Icons.receipt_outlined, size: 18),
              label: const Text('Xem Phiếu Tạm Tính (Bill kiểm món)'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.primary,
                side: const BorderSide(color: AppColors.primary),
                padding: const EdgeInsets.symmetric(vertical: 11),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showPreCheckoutBillDialog() {
    showDialog(
      context: context,
      builder: (ctx) {
        return Dialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Text(
                      AppConstants.appName.toUpperCase(),
                      style: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 18,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Center(
                    child: Text(
                      'PHIẾU KIỂM MÓN / TẠM TÍNH',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        letterSpacing: 1.1,
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(
                          'Bàn: ${widget.order.tableName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                      Text(
                        'Giờ vào: ${widget.order.openedAt.hour.toString().padLeft(2, '0')}:${widget.order.openedAt.minute.toString().padLeft(2, '0')}',
                        style: const TextStyle(color: Colors.grey),
                      ),
                    ],
                  ),
                  const Divider(thickness: 1.5, height: 20),
                  const Row(
                    children: [
                      Expanded(
                        flex: 4,
                        child: Text(
                          'Món',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      Expanded(
                        flex: 1,
                        child: Text(
                          'SL',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: Text(
                          'Đơn giá',
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      Expanded(
                        flex: 3,
                        child: Text(
                          'T.Tiền',
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ...widget.order.items.map((item) {
                    final itemTotal = item.unitPrice * item.quantity;
                    final cleanNote = AiTracker.cleanDisplayNote(item.note);
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                flex: 4,
                                child: Text(
                                  item.itemName,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              Expanded(
                                flex: 1,
                                child: Text(
                                  '${item.quantity}',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              Expanded(
                                flex: 2,
                                child: Text(
                                  MoneyFormatter.format(item.unitPrice),
                                  textAlign: TextAlign.right,
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ),
                              Expanded(
                                flex: 3,
                                child: Text(
                                  MoneyFormatter.format(itemTotal),
                                  textAlign: TextAlign.right,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (cleanNote.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(left: 4, top: 2),
                              child: Text(
                                '• $cleanNote',
                                style: const TextStyle(
                                  fontSize: 10,
                                  color: Colors.grey,
                                  fontStyle: FontStyle.italic,
                                ),
                              ),
                            ),
                        ],
                      ),
                    );
                  }),
                  const Divider(thickness: 1, height: 20),
                  _billRow('Tiền món ăn:', MoneyFormatter.format(_foodSubtotal)),
                  if (_damageFeeTotal > 0)
                    _billRow(
                      'Phụ thu hư hại / đổ vỡ:',
                      MoneyFormatter.format(_damageFeeTotal),
                      color: AppColors.error,
                    ),
                  if (_discount > 0)
                    _billRow(
                      'Giảm giá:',
                      '-${MoneyFormatter.format(_discount)}',
                      color: AppColors.error,
                    ),
                  _billRow('VAT (8%):', MoneyFormatter.format(_vatAmount)),
                  const Divider(thickness: 1.5, height: 16),
                  _billRow(
                    'TỔNG CỘNG:',
                    MoneyFormatter.format(_total),
                    isBold: true,
                    fontSize: 16,
                    color: AppColors.primary,
                  ),
                  const SizedBox(height: 16),
                  const Center(
                    child: Text(
                      'Phiếu tạm tính dùng để đối chiếu món trước khi thanh toán.\nCảm ơn quý khách đã ghé thăm!',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 10,
                        color: Colors.grey,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('Đóng'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _billRow(
    String label,
    String value, {
    bool isBold = false,
    double fontSize = 13,
    Color? color,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: isBold ? FontWeight.bold : FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _customerCard() => _card(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle('👤 Khách hàng (tuỳ chọn)'),
        if (_customer != null)
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.success.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: AppColors.success.withValues(alpha: 0.3),
              ),
            ),
            child: Row(
              children: [
                const Icon(Icons.person, color: AppColors.success),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _customer!.fullName,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      Text(
                        '${_customer!.phone} · ${_customer!.totalPoints} điểm',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => _updateSelectedCustomer(null),
                ),
              ],
            ),
          )
        else
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _phoneCtrl,
                      keyboardType: TextInputType.phone,
                      decoration: InputDecoration(
                        hintText: 'Nhập số điện thoại khách...',
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  AppButton(
                    label: 'Tìm',
                    onPressed: _findCustomer,
                    isLoading: _isFindingCustomer,
                    height: 44,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  TextButton.icon(
                    onPressed: () async {
                      final selected = await Navigator.push<Customer>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const CustomerLookupScreen(),
                        ),
                      );
                      if (selected != null && mounted) {
                        _phoneCtrl.text = selected.phone;
                        _updateSelectedCustomer(selected);
                      }
                    },
                    icon: const Icon(Icons.person_search_outlined, size: 18),
                    label: const Text('Tra cứu nâng cao'),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      final registered = await Navigator.push<Customer>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => CustomerRegisterScreen(
                            prefillPhone: _phoneCtrl.text.trim(),
                          ),
                        ),
                      );
                      if (registered != null && mounted) {
                        _phoneCtrl.text = registered.phone;
                        _updateSelectedCustomer(registered);
                      }
                    },
                    icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
                    label: const Text('Đăng ký khách mới'),
                  ),
                ],
              ),
            ],
          ),
      ],
    ),
  );

  Widget _voucherCard() {
    final hasDiscount = _voucher != null || _campaign != null;
    String codeText = '';
    int discountPercent = 0;
    if (_voucher != null) {
      codeText = _voucher!.voucherCode;
      discountPercent = _voucher!.discountAmount.toInt();
    } else if (_campaign != null) {
      codeText = _campaign!.code;
      discountPercent = _campaign!.discountValue.toInt();
    }

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle('🎟️ Mã voucher / Khuyến mãi (tuỳ chọn)'),
          if (hasDiscount)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: AppColors.primary.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                children: [
                  const Icon(Icons.local_offer, color: AppColors.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$codeText — Giảm $discountPercent%',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => setState(() {
                      _voucher = null;
                      _campaign = null;
                      _voucherCtrl.clear();
                    }),
                  ),
                ],
              ),
            )
          else
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _voucherCtrl,
                    decoration: InputDecoration(
                      hintText: 'Nhập mã voucher hoặc khuyến mãi...',
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                AppButton(
                  label: 'Áp dụng',
                  onPressed: _validateVoucher,
                  isLoading: _isValidatingVoucher,
                  height: 44,
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _paymentMethodCard() => _card(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle('💳 Phương thức thanh toán'),
        RadioGroup<int>(
          groupValue: _paymentMethod,
          onChanged: (v) {
            AppHaptics.selection();
            setState(() => _paymentMethod = v!);
          },
          child: Column(
            children:
                [
                  (0, Icons.money, 'Tiền mặt'),
                  (1, Icons.credit_card, 'Thẻ'),
                  (2, Icons.qr_code, 'QR Code'),
                ].map((e) {
                  final (val, icon, label) = e;
                  return RadioListTile<int>(
                    value: val,
                    title: Row(
                      children: [
                        Icon(icon, size: 18, color: AppColors.primary),
                        const SizedBox(width: 8),
                        Text(label),
                      ],
                    ),
                    contentPadding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                    activeColor: AppColors.primary,
                  );
                }).toList(),
          ),
        ),
      ],
    ),
  );

  Widget _totalsCard() => _card(
    child: Column(
      children: [
        _totalRow('Tiền món ăn', _foodSubtotal),
        if (_damageFeeTotal > 0)
          _totalRow(
            'Phụ thu hư hại / đổ vỡ',
            _damageFeeTotal,
            color: AppColors.error,
          ),
        if (_breakdown.manualDiscountAmount > 0)
          _totalRow(
            'Giảm giá Voucher / KM',
            -_breakdown.manualDiscountAmount,
            color: AppColors.success,
          ),
        if (_breakdown.slaDiscountAmount > 0)
          _totalRow(
            'Bồi hoàn món trễ (-${_slaCompPct.toInt()}%)',
            -_breakdown.slaDiscountAmount,
            color: AppColors.success,
          ),
        _totalRow('VAT (${_vat.toStringAsFixed(0)}%)', _vatAmount),
        const Divider(height: 20),
        _totalRow(
          'Tổng cộng',
          _total,
          isBold: true,
          fontSize: 18,
          color: AppColors.primary,
        ),
      ],
    ),
  );

  Widget _totalRow(
    String label,
    double amount, {
    bool isBold = false,
    double fontSize = 14,
    Color? color,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ),
        const SizedBox(width: 8),
        MoneyText(
          amount.abs(),
          fontSize: fontSize,
          fontWeight: isBold ? FontWeight.bold : FontWeight.w600,
          color: color,
        ),
      ],
    ),
  );
}
