import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:doanquanlyquananai_mobileapp/core/constants/app_colors.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/money_formatter.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/receipt_formatter.dart';
import 'package:doanquanlyquananai_mobileapp/models/customer/customer.dart';
import 'package:doanquanlyquananai_mobileapp/models/invoice/checkout_response.dart';
import 'package:doanquanlyquananai_mobileapp/services/invoice_service.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/alert/ai_alert_badge.dart';
import 'package:doanquanlyquananai_mobileapp/widgets/common/app_button.dart';
import 'package:qr_flutter/qr_flutter.dart';

class InvoiceSuccessScreen extends StatefulWidget {
  final CheckoutResponse response;
  final Customer? customer;

  const InvoiceSuccessScreen({
    super.key,
    required this.response,
    this.customer,
  });

  @override
  State<InvoiceSuccessScreen> createState() => _InvoiceSuccessScreenState();
}

class _InvoiceSuccessScreenState extends State<InvoiceSuccessScreen> {
  bool _loadingReceipt = false;

  Future<void> _showThermalReceiptDialog() async {
    if (_loadingReceipt) return;
    setState(() => _loadingReceipt = true);

    String receiptText = ReceiptFormatter.fromCheckoutResponse(
      widget.response,
      customerName: widget.customer?.fullName,
    );

    if (widget.response.invoiceId > 0) {
      try {
        final res = await InvoiceService().getById(widget.response.invoiceId);
        if (res.isSuccess && res.data != null) {
          receiptText = ReceiptFormatter.fromInvoice(
            res.data!,
            earnedPointsOverride: widget.response.earnedPoints,
          );
        }
      } catch (_) {}
    }

    if (!mounted) return;
    setState(() => _loadingReceipt = false);

    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text(
          'Hóa đơn in nhiệt (58mm)',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
        content: SingleChildScrollView(
          child: Container(
            width: double.maxFinite,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFCBD5E1)),
            ),
            child: SelectableText(
              receiptText,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                height: 1.35,
                color: Colors.black87,
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('Đóng'),
          ),
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: receiptText));
              if (!dialogCtx.mounted) return;
              Navigator.pop(dialogCtx);
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Đã sao chép hóa đơn in vào khay nhớ tạm!'),
                ),
              );
            },
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('Sao chép'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final response = widget.response;
    final customer = widget.customer;
    final hasAlert = response.aiAlert != null && response.aiAlert!.isAnomaly;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              const SizedBox(height: 20),

              // Success icon
              Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(
                  color: AppColors.success.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.check_circle_rounded,
                  size: 56,
                  color: AppColors.success,
                ),
              ),
              const SizedBox(height: 16),

              const Text(
                'Thanh Toán Thành Công!',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              Text(
                response.invoiceNo,
                style: TextStyle(
                  fontSize: 14,
                  color: AppColors.textSecondary,
                  letterSpacing: 1.2,
                ),
              ),
              const SizedBox(height: 32),

              // Receipt card
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.07),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  children: [
                    _receiptRow(
                      label: 'Tổng tiền',
                      value: MoneyFormatter.format(response.totalAmount),
                      isLarge: true,
                    ),
                    const Divider(height: 24),

                    if (customer != null) ...[
                      _receiptRow(
                        label: 'Khách hàng',
                        value: customer.fullName,
                      ),
                      _receiptRow(
                        label: 'Điểm tích lũy',
                        value: '+${response.earnedPoints} điểm 🎉',
                        valueColor: AppColors.success,
                      ),
                      const SizedBox(height: 8),
                    ] else ...[
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppColors.primary.withValues(alpha: 0.2)),
                        ),
                        child: Column(
                          children: [
                            const Text(
                              'Khách hàng quét mã để nhận điểm & xem hóa đơn',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                color: AppColors.textSecondary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.all(8),
                              color: Colors.white,
                              child: QrImageView(
                                data: 'INVOICE:${response.invoiceNo}',
                                version: QrVersions.auto,
                                size: 140.0,
                                backgroundColor: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // AI Alert (nếu có)
              if (hasAlert) ...[
                AiAlertBadge(alert: response.aiAlert!, expanded: true),
                const SizedBox(height: 16),
              ],

              const SizedBox(height: 8),
              AppButtonWide(
                label: 'Xem & Sao chép hóa đơn in',
                icon: Icons.print_rounded,
                isOutlined: true,
                isLoading: _loadingReceipt,
                onPressed: _showThermalReceiptDialog,
              ),
              const SizedBox(height: 12),
              AppButtonWide(
                label: 'Về Danh Sách Bàn',
                onPressed: () {
                  // Pop về root (tất cả màn hình trên stack)
                  Navigator.of(context).popUntil((route) => route.isFirst);
                },
                color: AppColors.primary,
              ),
              const SizedBox(height: 12),
              AppButtonWide(
                label: 'Đơn Mới',
                isOutlined: true,
                onPressed: () {
                  Navigator.of(context).popUntil((route) => route.isFirst);
                },
              ),
              const SizedBox(height: 20),
            ],
          ),
        ),
      ),
    );
  }

  Widget _receiptRow({
    required String label,
    required String value,
    bool isLarge = false,
    Color? valueColor,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: isLarge ? 16 : 14,
                color: AppColors.textSecondary,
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
                fontSize: isLarge ? 20 : 14,
                fontWeight: isLarge ? FontWeight.bold : FontWeight.w600,
                color: valueColor ?? (isLarge ? AppColors.primary : AppColors.textPrimary),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
