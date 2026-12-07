class DamageCause {
  static const String customer = 'CUSTOMER';
  static const String staff = 'STAFF';
  static const String restaurant = 'RESTAURANT';

  static String label(String cause) {
    switch (cause) {
      case customer:
        return 'Khách làm vỡ (Tính vào bill)';
      case staff:
        return 'Nhân viên làm hỏng';
      case restaurant:
      default:
        return 'Hao mòn / Nhà hàng chịu';
    }
  }
}

class DamageStatus {
  static const String pending = 'PENDING';
  static const String approved = 'APPROVED';
  static const String rejected = 'REJECTED';
  static const String billed = 'BILLED';

  static String label(String status) {
    switch (status) {
      case billed:
        return 'Đã cộng vào bill';
      case approved:
        return 'Đã duyệt';
      case rejected:
        return 'Từ chối';
      case pending:
      default:
        return 'Chờ duyệt';
    }
  }
}

class AssetTemplate {
  final int? assetId;
  final String name;
  final String category;
  final double unitCost;

  const AssetTemplate({
    this.assetId,
    required this.name,
    required this.category,
    required this.unitCost,
  });
}

class DamageReport {
  final String reportKey;
  final int? dbReportId;
  final int? assetId;
  final int? logId;
  final int branchId;
  final String assetName;
  final int? tableId;
  final String? tableName;
  final int? orderId;
  final int quantity;
  final double unitCost;
  final double amount;
  final String responsibleParty;
  final String? note;
  final String? photoUrl;
  final String status;
  final int reportedBy;
  final String? reporterName;
  final int? approvedBy;
  final String? reviewNote;
  final DateTime createdAt;

  const DamageReport({
    required this.reportKey,
    this.dbReportId,
    this.assetId,
    this.logId,
    required this.branchId,
    required this.assetName,
    this.tableId,
    this.tableName,
    this.orderId,
    required this.quantity,
    required this.unitCost,
    required this.amount,
    required this.responsibleParty,
    this.note,
    this.photoUrl,
    required this.status,
    required this.reportedBy,
    this.reporterName,
    this.approvedBy,
    this.reviewNote,
    required this.createdAt,
  });

  bool get isPending => status == DamageStatus.pending;
}
