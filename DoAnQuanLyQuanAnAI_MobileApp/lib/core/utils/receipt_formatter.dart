import 'package:doanquanlyquananai_mobileapp/config/constants.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/ai_tracker.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/money_formatter.dart';
import 'package:doanquanlyquananai_mobileapp/models/invoice/checkout_response.dart';
import 'package:doanquanlyquananai_mobileapp/models/invoice/invoice.dart';
import 'package:doanquanlyquananai_mobileapp/services/asset_damage_service.dart';
import 'package:intl/intl.dart';

/// Tiện ích định dạng hóa đơn in nhiệt chuẩn khổ giấy 58mm / 80mm (ESC/POS text).
class ReceiptFormatter {
  static const int defaultLineWidth = 32;

  static String _repeat(String ch, int count) =>
      List.filled(count, ch).join();

  static String _center(String text, int width) {
    final trimmed = text.trim();
    if (trimmed.length >= width) return trimmed;
    final leftPad = ((width - trimmed.length) / 2).floor();
    return '${' ' * leftPad}$trimmed';
  }

  static String _twoCol(String left, String right, int width) {
    final cleanLeft = left.trim();
    final cleanRight = right.trim();
    if (cleanLeft.length + cleanRight.length + 1 <= width) {
      final spaces = width - cleanLeft.length - cleanRight.length;
      return '$cleanLeft${' ' * spaces}$cleanRight';
    }
    return '$cleanLeft\n${' ' * (width - cleanRight.length).clamp(0, width)}$cleanRight';
  }

  /// Sinh nội dung hóa đơn văn bản chuẩn 32 ký tự/dòng từ [Invoice] hoặc [CheckoutResponse].
  static String formatThermalReceipt({
    required String invoiceNo,
    required DateTime paidAt,
    required double subtotal,
    required double discountAmount,
    double discountPercent = 0,
    required double vatAmount,
    double vatPercent = 8,
    required double totalAmount,
    String? restaurantName,
    String? tableName,
    String? staffName,
    String? customerName,
    int earnedPoints = 0,
    String? paymentMethodLabel,
    List<InvoiceItem> items = const [],
    int lineWidth = defaultLineWidth,
  }) {
    final w = lineWidth < 24 ? 24 : lineWidth;
    final divider = _repeat('-', w);
    final doubleDivider = _repeat('=', w);
    final title = (restaurantName == null || restaurantName.trim().isEmpty)
        ? AppConstants.appName.toUpperCase()
        : restaurantName.trim().toUpperCase();

    final buf = StringBuffer();
    buf.writeln(_center(title, w));
    buf.writeln(_center('HOA DON THANH TOAN', w));
    buf.writeln(doubleDivider);
    buf.writeln('So HD : $invoiceNo');
    buf.writeln('Ngay  : ${DateFormat('dd/MM/yyyy HH:mm').format(paidAt)}');
    if (tableName != null && tableName.trim().isNotEmpty) {
      buf.writeln('Ban   : ${tableName.trim()}');
    }
    if (staffName != null && staffName.trim().isNotEmpty) {
      buf.writeln('Thu ngan: ${staffName.trim()}');
    }
    if (paymentMethodLabel != null && paymentMethodLabel.trim().isNotEmpty) {
      buf.writeln('PT TT : ${paymentMethodLabel.trim()}');
    }
    buf.writeln(divider);

    if (items.isNotEmpty) {
      final damageItems = items
          .where(
            (i) =>
                AiTracker.isDamageFeeItem(i.note) ||
                i.itemName == AssetDamageService.systemDamageItemName,
          )
          .toList();
      final foodItems = items
          .where(
            (i) =>
                !AiTracker.isDamageFeeItem(i.note) &&
                i.itemName != AssetDamageService.systemDamageItemName,
          )
          .toList();

      buf.writeln(_twoCol('Mon (SL x Gia)', 'Thanh tien', w));
      buf.writeln(divider);
      for (final item in foodItems) {
        buf.writeln(item.itemName);
        final qtyPrice =
            '  ${item.quantity} x ${MoneyFormatter.format(item.unitPrice)}';
        final lineAmt = MoneyFormatter.format(item.lineTotal);
        buf.writeln(_twoCol(qtyPrice, lineAmt, w));
      }
      if (damageItems.isNotEmpty) {
        buf.writeln(divider);
        buf.writeln('Phu thu hu hai / do vo:');
        for (final item in damageItems) {
          final cleanNote = AiTracker.cleanDisplayNote(item.note);
          final label = cleanNote.isNotEmpty ? cleanNote : item.itemName;
          buf.writeln(label);
          final qtyPrice =
              '  ${item.quantity} x ${MoneyFormatter.format(item.unitPrice)}';
          final lineAmt = MoneyFormatter.format(item.lineTotal);
          buf.writeln(_twoCol(qtyPrice, lineAmt, w));
        }
      }
      buf.writeln(divider);
    }

    buf.writeln(_twoCol('Tam tinh:', MoneyFormatter.format(subtotal), w));
    if (discountAmount > 0) {
      final pctStr = discountPercent > 0
          ? ' (${discountPercent.toStringAsFixed(0)}%)'
          : '';
      buf.writeln(
        _twoCol('Giam gia$pctStr:', '-${MoneyFormatter.format(discountAmount)}', w),
      );
    }
    if (vatAmount > 0) {
      buf.writeln(
        _twoCol(
          'VAT (${vatPercent.toStringAsFixed(0)}%):',
          MoneyFormatter.format(vatAmount),
          w,
        ),
      );
    }
    buf.writeln(doubleDivider);
    buf.writeln(_twoCol('TONG CONG:', MoneyFormatter.format(totalAmount), w));
    buf.writeln(doubleDivider);

    if (customerName != null && customerName.trim().isNotEmpty) {
      buf.writeln('Khach hang: ${customerName.trim()}');
      if (earnedPoints > 0) {
        buf.writeln('Diem tich luy: +$earnedPoints diem');
      }
      buf.writeln(divider);
    }

    buf.writeln(_center('Cam on quy khach!', w));
    buf.write(_center('Hen gap lai!', w));
    return buf.toString();
  }

  static String fromInvoice(Invoice invoice, {int? earnedPointsOverride}) {
    return formatThermalReceipt(
      invoiceNo: invoice.invoiceNo,
      paidAt: invoice.paidAt,
      subtotal: invoice.subtotal,
      discountAmount: invoice.discountAmount,
      discountPercent: invoice.discountPercent,
      vatAmount: invoice.vatAmount,
      vatPercent: invoice.vatPercent,
      totalAmount: invoice.totalAmount,
      tableName: invoice.tableName,
      staffName: invoice.staffName,
      customerName: invoice.customerName,
      earnedPoints: earnedPointsOverride ?? invoice.earnedPoints,
      paymentMethodLabel: invoice.paymentMethodLabel,
      items: invoice.items,
    );
  }

  static String fromCheckoutResponse(
    CheckoutResponse response, {
    String? customerName,
  }) {
    return formatThermalReceipt(
      invoiceNo: response.invoiceNo,
      paidAt: DateTime.now(),
      subtotal: response.totalAmount,
      discountAmount: 0,
      vatAmount: 0,
      totalAmount: response.totalAmount,
      customerName: customerName,
      earnedPoints: response.earnedPoints,
    );
  }
}
