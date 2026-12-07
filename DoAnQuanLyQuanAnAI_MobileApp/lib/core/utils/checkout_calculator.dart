/// Kết quả phân tách chi phí thanh toán (món ăn vs phụ thu hư hại, giảm giá, VAT, điểm thưởng).
class CheckoutBreakdown {
  final double foodSubtotal;
  final double damageFeeTotal;
  final double subtotal;
  final double manualDiscountAmount;
  final double slaDiscountAmount;
  final double totalDiscountAmount;
  final double foodNet;
  final double taxableAmount;
  final double vatAmount;
  final double totalAmount;
  final int estimatedEarnedPoints;

  const CheckoutBreakdown({
    required this.foodSubtotal,
    required this.damageFeeTotal,
    required this.subtotal,
    required this.manualDiscountAmount,
    required this.slaDiscountAmount,
    required this.totalDiscountAmount,
    required this.foodNet,
    required this.taxableAmount,
    required this.vatAmount,
    required this.totalAmount,
    required this.estimatedEarnedPoints,
  });
}

/// Bộ tính tiền thuần tách bạch món ăn và phụ thu hư hại tài sản.
/// Khớp 100% với công thức trong RPC `checkout_order` trên PostgreSQL.
class CheckoutCalculator {
  static CheckoutBreakdown calculate({
    required double foodSubtotal,
    required double damageFeeTotal,
    double voucherOrCampaignPercent = 0.0,
    double? maxCampaignDiscount,
    double slaCompPercent = 0.0,
    double vatPercent = 8.0,
  }) {
    final safeFood = foodSubtotal < 0 ? 0.0 : foodSubtotal;
    final safeDamage = damageFeeTotal < 0 ? 0.0 : damageFeeTotal;
    final safeVat = vatPercent < 0 ? 0.0 : vatPercent;

    double manualDiscount = 0.0;
    if (voucherOrCampaignPercent > 0 && safeFood > 0) {
      final raw = safeFood * voucherOrCampaignPercent / 100.0;
      final capped = (maxCampaignDiscount != null &&
              maxCampaignDiscount > 0 &&
              raw > maxCampaignDiscount)
          ? maxCampaignDiscount
          : raw;
      manualDiscount = capped.clamp(0.0, safeFood);
    }

    double slaDiscount = 0.0;
    if (slaCompPercent > 0 && safeFood > 0) {
      slaDiscount = (safeFood * slaCompPercent.clamp(0.0, 50.0) / 100.0)
          .clamp(0.0, safeFood);
    }

    // Tổng chiết khấu không bao giờ vượt quá phần tiền món ăn (không giảm vào đền bù hư hại)
    final totalDiscount = (manualDiscount + slaDiscount).clamp(0.0, safeFood);
    final foodNet = (safeFood - totalDiscount).clamp(0.0, double.infinity);
    final taxableAmount = foodNet + safeDamage;
    final vatAmount = taxableAmount * safeVat / 100.0;
    final totalAmount = (taxableAmount + vatAmount).clamp(0.0, double.infinity);
    final points = (foodNet / 100000).floor();

    return CheckoutBreakdown(
      foodSubtotal: safeFood,
      damageFeeTotal: safeDamage,
      subtotal: safeFood + safeDamage,
      manualDiscountAmount: manualDiscount,
      slaDiscountAmount: slaDiscount,
      totalDiscountAmount: totalDiscount,
      foodNet: foodNet,
      taxableAmount: taxableAmount,
      vatAmount: vatAmount,
      totalAmount: totalAmount,
      estimatedEarnedPoints: points,
    );
  }
}
