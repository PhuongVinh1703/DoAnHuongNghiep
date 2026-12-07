import 'dart:math' as math;

class AiTracker {
  static const String billReqTag = '[BILL_REQ]';
  static const String kdsReadyTag = '[KDS_READY]';
  static const String itemDoneTag = '[DONE]';
  static const String itemCookingTag = '[COOKING]';
  static const String itemUrgeTag = '[URGE]';
  static const String itemSlowCompTag = '[SLOW_COMP]';
  static const String itemDamageFeeTag = '[DAMAGE_FEE]';
  static const String itemKdsOutOfStockTag = '[KDS_OOS]';

  DateTime? _orderStartTime;
  DateTime? _confirmTime;
  int _voidCount = 0;
  int _totalAdded = 0;
  int _totalRemoved = 0;
  int _removedAfterConfirm = 0;
  bool _hasConfirmed = false;

  double? _cancelRate;

  AiTracker();

  AiTracker.fromRaw({
    DateTime? startTime,
    DateTime? confirmTime,
    int voidCount = 0,
    int totalAdded = 0,
    int totalRemoved = 0,
    int removedAfterConfirm = 0,
    bool hasConfirmed = false,
    double? cancelRate,
  })  : _orderStartTime = startTime,
        _confirmTime = confirmTime,
        _voidCount = voidCount,
        _totalAdded = totalAdded,
        _totalRemoved = totalRemoved,
        _removedAfterConfirm = removedAfterConfirm,
        _hasConfirmed = hasConfirmed,
        _cancelRate = cancelRate;

  void startOrder() => _orderStartTime ??= DateTime.now();

  void onItemAdded(int qty) {
    if (qty > 0) {
      _totalAdded += qty;
    }
  }

  void onItemRemoved(int qty) {
    if (qty > 0) {
      _totalRemoved += qty;
      _voidCount++;
      if (_hasConfirmed) _removedAfterConfirm += qty;
    }
  }

  void onOrderConfirmed() {
    _hasConfirmed = true;
    _confirmTime ??= DateTime.now();
  }

  double get sessionDuration {
    if (_orderStartTime == null) return 0;
    return DateTime.now().difference(_orderStartTime!).inSeconds.toDouble();
  }

  double get checkoutTimeSec {
    if (_confirmTime != null) {
      final sec = DateTime.now().difference(_confirmTime!).inSeconds.toDouble();
      return sec > 0 ? sec : sessionDuration;
    }
    return sessionDuration;
  }

  double get addRemoveRatio =>
      _totalAdded == 0 ? 0.0 : _totalRemoved / _totalAdded;

  int get voidCount => _voidCount;
  int get totalAdded => _totalAdded;
  int get totalRemoved => _totalRemoved;
  int get itemsRemovedAfterConfirm => _removedAfterConfirm;
  bool get hasConfirmed => _hasConfirmed;
  DateTime? get confirmTime => _confirmTime;
  double get cancelRate => _cancelRate ?? 0.0;

  void reset() {
    _orderStartTime = null;
    _confirmTime = null;
    _voidCount = 0;
    _totalAdded = 0;
    _totalRemoved = 0;
    _removedAfterConfirm = 0;
    _hasConfirmed = false;
    _cancelRate = null;
  }

  /// Mã hóa các chỉ số hành vi AI vào chuỗi tag ẩn để lưu vào Orders.Note
  String encodeToNoteTag() {
    final ct = _confirmTime?.millisecondsSinceEpoch ?? 0;
    return '[AI:v=$_voidCount,a=$_totalAdded,r=$_totalRemoved,rac=$_removedAfterConfirm,ct=$ct]';
  }

  /// Khôi phục và gộp dữ liệu AiTracker từ Orders.Note và localTracker
  static AiTracker mergeFromOrderNote(
    String? note,
    AiTracker localTracker, {
    DateTime? openedAt,
  }) {
    int remoteVoid = 0;
    int remoteAdded = 0;
    int remoteRemoved = 0;
    int remoteRac = 0;
    int remoteCtEpoch = 0;

    if (note != null && note.isNotEmpty) {
      final match = RegExp(
        r'\[AI:v=(\d+),a=(\d+),r=(\d+),rac=(\d+),ct=(\d+)\]',
      ).firstMatch(note);

      if (match != null) {
        remoteVoid = int.tryParse(match.group(1) ?? '0') ?? 0;
        remoteAdded = int.tryParse(match.group(2) ?? '0') ?? 0;
        remoteRemoved = int.tryParse(match.group(3) ?? '0') ?? 0;
        remoteRac = int.tryParse(match.group(4) ?? '0') ?? 0;
        remoteCtEpoch = int.tryParse(match.group(5) ?? '0') ?? 0;
      }
    }

    final mergedVoid = math.max(remoteVoid, localTracker.voidCount);
    final mergedAdded = math.max(remoteAdded, localTracker.totalAdded);
    final mergedRemoved = math.max(remoteRemoved, localTracker.totalRemoved);
    final mergedRac = math.max(remoteRac, localTracker.itemsRemovedAfterConfirm);

    DateTime? mergedConfirm;
    if (remoteCtEpoch > 0) {
      mergedConfirm = DateTime.fromMillisecondsSinceEpoch(remoteCtEpoch);
    } else {
      mergedConfirm = localTracker.confirmTime;
    }

    final hasConfirmed =
        (remoteCtEpoch > 0) || localTracker.hasConfirmed || (mergedRac > 0);

    return AiTracker.fromRaw(
      startTime: openedAt ?? localTracker._orderStartTime,
      confirmTime: mergedConfirm,
      voidCount: mergedVoid,
      totalAdded: mergedAdded,
      totalRemoved: mergedRemoved,
      removedAfterConfirm: mergedRac,
      hasConfirmed: hasConfirmed,
      cancelRate: localTracker.cancelRate,
    );
  }

  /// Trích xuất số điện thoại khách đặt bàn được gắn tự động vào đơn hàng ([CUS_PHONE:09xxx])
  static String? extractCustomerPhone(String? note) {
    if (note == null || note.isEmpty) return null;
    final match = RegExp(r'\[CUS_PHONE:([^\]]+)\]').firstMatch(note);
    final phone = match?.group(1)?.trim();
    return (phone != null && phone.isNotEmpty) ? phone : null;
  }

  /// Tạo chuỗi tag [CUS_PHONE:...] để gắn vào Order khi mở bàn từ phiếu đặt chỗ
  static String formatCustomerPhoneTag(String phone) {
    final cleaned = phone.trim();
    return cleaned.isEmpty ? '' : '[CUS_PHONE:$cleaned]';
  }

  /// Kiểm tra bàn có đang yêu cầu tính tiền hay không
  static bool isPaymentRequested(String? note) {
    if (note == null || note.isEmpty) return false;
    return note.contains(billReqTag);
  }

  /// Kiểm tra bếp đã báo chế biến xong toàn bộ đơn hay chưa
  static bool isKitchenReady(String? note) {
    if (note == null || note.isEmpty) return false;
    return note.contains(kdsReadyTag);
  }

  /// Kiểm tra từng món ăn riêng lẻ đã được bếp chế biến xong chưa
  static bool isItemDone(String? note) {
    if (note == null || note.isEmpty) return false;
    return note.contains(itemDoneTag);
  }

  /// Kiểm tra món ăn đang ở trạng thái Bếp đang nấu
  static bool isItemCooking(String? note) {
    if (note == null || note.isEmpty) return false;
    return note.contains(itemCookingTag) && !isItemDone(note);
  }

  /// Kiểm tra món ăn có đang bị Phục vụ bấm hối bếp không
  static bool isItemUrged(String? note) {
    if (note == null || note.isEmpty) return false;
    return note.contains(itemUrgeTag) && !isItemDone(note);
  }

  /// Kiểm tra món bị hủy do quá SLA (không tính là gian lận)
  static bool isSlowCompItem(String? note) {
    if (note == null || note.isEmpty) return false;
    return note.contains(itemSlowCompTag);
  }

  /// Kiểm tra món bị hủy do Bếp báo hết món / nguyên liệu ([KDS_OOS])
  static bool isKdsOutOfStockItem(String? note) {
    if (note == null || note.isEmpty) return false;
    return note.contains(itemKdsOutOfStockTag);
  }

  /// Kiểm tra dòng OrderItem có phải phụ thu hư hại tài sản không
  static bool isDamageFeeItem(String? note) {
    if (note == null || note.isEmpty) return false;
    return note.contains(itemDamageFeeTag);
  }

  /// Trích xuất danh sách ID bàn phụ đang được gộp vào đơn này ([MERGED_TABLES:4,5])
  static List<int> extractMergedTableIds(String? note) {
    if (note == null || note.isEmpty) return const [];
    final match = RegExp(r'\[MERGED_TABLES:([^\]]+)\]').firstMatch(note);
    if (match == null) return const [];
    return (match.group(1) ?? '')
        .split(',')
        .map((s) => int.tryParse(s.trim()))
        .whereType<int>()
        .toSet()
        .toList();
  }

  static String formatMergedTablesTag(List<int> ids) {
    final unique = ids.toSet().toList()..sort();
    if (unique.isEmpty) return '';
    return '[MERGED_TABLES:${unique.join(',')}]';
  }

  /// Trích xuất OrderId đích nếu đơn này đã được gộp sang đơn khác
  static int? extractMergedIntoOrderId(String? note) {
    if (note == null || note.isEmpty) return null;
    final match = RegExp(r'\[MERGED_INTO:(\d+)\]').firstMatch(note);
    return match != null ? int.tryParse(match.group(1) ?? '') : null;
  }

  /// Trích xuất % giảm giá bồi hoàn món chậm ([SLACOMP:10])
  static double extractSlaCompPercent(String? note) {
    if (note == null || note.isEmpty) return 0.0;
    final match = RegExp(r'\[SLACOMP:([0-9]+(?:\.[0-9]+)?)\]').firstMatch(note);
    if (match == null) return 0.0;
    return (double.tryParse(match.group(1) ?? '0') ?? 0.0).clamp(0.0, 50.0);
  }

  static String formatSlaCompTag(double pct) {
    if (pct <= 0) return '';
    final formatted = pct == pct.roundToDouble()
        ? pct.toInt().toString()
        : pct.toStringAsFixed(1);
    return '[SLACOMP:$formatted]';
  }

  /// Trích xuất số lần gộp/tách bàn trong phiên ([MS_CNT:n])
  static int extractMergeSplitCount(String? note) {
    if (note == null || note.isEmpty) return 0;
    final match = RegExp(r'\[MS_CNT:(\d+)\]').firstMatch(note);
    return match != null ? (int.tryParse(match.group(1) ?? '0') ?? 0) : 0;
  }

  static String _preserveItemStatusTags(
    String? currentNote, {
    bool? isDone,
    bool? isCooking,
    bool? isUrged,
    bool? isSlowComp,
    bool? isDamageFee,
    bool? isKdsOos,
  }) {
    final clean = cleanDisplayNote(currentNote);
    final done = isDone ?? isItemDone(currentNote);
    final cooking = done ? false : (isCooking ?? isItemCooking(currentNote));
    final urged = done ? false : (isUrged ?? isItemUrged(currentNote));
    final slowComp = isSlowComp ?? isSlowCompItem(currentNote);
    final damageFee = isDamageFee ?? isDamageFeeItem(currentNote);
    final kdsOos = isKdsOos ?? isKdsOutOfStockItem(currentNote);

    final parts = <String>[];
    if (clean.isNotEmpty) parts.add(clean);
    if (damageFee) parts.add(itemDamageFeeTag);
    if (slowComp) parts.add(itemSlowCompTag);
    if (kdsOos) parts.add(itemKdsOutOfStockTag);
    if (urged) parts.add(itemUrgeTag);
    if (cooking) parts.add(itemCookingTag);
    if (done) parts.add(itemDoneTag);
    return parts.join(' ').trim();
  }

  /// Gán hoặc gỡ tag [DONE] cho ghi chú của món ăn (khi xong sẽ tự xóa [COOKING] & [URGE])
  static String setItemDone(String? currentNote, bool isDone) {
    return _preserveItemStatusTags(
      currentNote,
      isDone: isDone,
      isCooking: isDone ? false : null,
      isUrged: isDone ? false : null,
    );
  }

  /// Gán hoặc gỡ tag [COOKING] cho ghi chú của món ăn
  static String setItemCooking(String? currentNote, bool cooking) {
    return _preserveItemStatusTags(
      currentNote,
      isDone: cooking ? false : null,
      isCooking: cooking,
    );
  }

  /// Gán hoặc gỡ tag [URGE] (hối bếp) cho ghi chú của món ăn
  static String setItemUrged(String? currentNote, bool urged) {
    return _preserveItemStatusTags(currentNote, isUrged: urged);
  }

  /// Xóa sạch các tag kỹ thuật để hiển thị ghi chú món sạch đẹp cho khách và nhân viên
  static String cleanDisplayNote(String? note) {
    if (note == null || note.isEmpty) return '';
    return note
        .replaceAll(RegExp(r'\[AI:[^\]]*\]'), '')
        .replaceAll(RegExp(r'\[CUS_PHONE:[^\]]*\]'), '')
        .replaceAll(RegExp(r'\[MERGED_TABLES:[^\]]*\]'), '')
        .replaceAll(RegExp(r'\[MERGED_INTO:[^\]]*\]'), '')
        .replaceAll(RegExp(r'\[SLACOMP:[^\]]*\]'), '')
        .replaceAll(RegExp(r'\[MS_CNT:[^\]]*\]'), '')
        .replaceAll(billReqTag, '')
        .replaceAll(kdsReadyTag, '')
        .replaceAll(itemDoneTag, '')
        .replaceAll(itemCookingTag, '')
        .replaceAll(itemUrgeTag, '')
        .replaceAll(itemSlowCompTag, '')
        .replaceAll(itemDamageFeeTag, '')
        .replaceAll(itemKdsOutOfStockTag, '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Ghép lại ghi chú của khách với các tag trạng thái, bàn gộp, bồi hoàn SLA, SĐT khách và chỉ số AI
  static String buildUpdatedNote({
    String? currentNote,
    bool? requestPayment,
    bool? kitchenReady,
    String? customerPhone,
    AiTracker? tracker,
    List<int>? mergedTableIds,
    double? slaCompPercent,
    int? mergeSplitCount,
  }) {
    final cleanText = cleanDisplayNote(currentNote);
    final bool reqPay = requestPayment ?? isPaymentRequested(currentNote);
    final bool kdsDone = kitchenReady ?? isKitchenReady(currentNote);
    final String? phone = customerPhone ?? extractCustomerPhone(currentNote);
    final List<int> mergedIds =
        mergedTableIds ?? extractMergedTableIds(currentNote);
    final double slaPct = slaCompPercent ?? extractSlaCompPercent(currentNote);
    final int msCount = mergeSplitCount ?? extractMergeSplitCount(currentNote);
    final int? mergedInto = extractMergedIntoOrderId(currentNote);

    final tags = <String>[];
    if (phone != null && phone.isNotEmpty) {
      tags.add(formatCustomerPhoneTag(phone));
    }
    if (mergedIds.isNotEmpty) {
      tags.add(formatMergedTablesTag(mergedIds));
    }
    if (mergedInto != null) {
      tags.add('[MERGED_INTO:$mergedInto]');
    }
    if (slaPct > 0) {
      tags.add(formatSlaCompTag(slaPct));
    }
    if (msCount > 0) {
      tags.add('[MS_CNT:$msCount]');
    }
    if (reqPay) {
      tags.add(billReqTag);
    }
    if (kdsDone) {
      tags.add(kdsReadyTag);
    }

    if (tracker != null) {
      tags.add(tracker.encodeToNoteTag());
    } else if (currentNote != null) {
      final aiMatch = RegExp(r'\[AI:[^\]]*\]').firstMatch(currentNote);
      if (aiMatch != null) {
        tags.add(aiMatch.group(0)!);
      }
    }

    final tagString = tags.join(' ');
    if (cleanText.isEmpty) {
      return tagString;
    }
    if (tagString.isEmpty) {
      return cleanText;
    }
    return '$cleanText $tagString';
  }
}
