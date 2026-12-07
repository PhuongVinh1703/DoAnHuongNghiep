import 'package:doanquanlyquananai_mobileapp/config/constants.dart';
import 'package:doanquanlyquananai_mobileapp/theme/app_colors.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Kết quả xác nhận lý do & quyền Quản lý khi hủy món đã vào bếp hoặc duyệt SLA.
typedef ManagerApprovalResult = ({String reason, int managerAccountId});

/// Hộp thoại bắt buộc nhập lý do + xác thực tài khoản Quản lý/Chủ quán
/// khi nhân viên phục vụ/thu ngân hủy món đã chế biến (`ItemStatus >= 1`)
/// hoặc duyệt giảm giá bồi hoàn SLA.
class ManagerVoidApprovalDialog extends StatefulWidget {
  final int currentAccountId;
  final int currentUserRole;
  final String title;
  final String subtitle;
  final String reasonLabel;
  final String reasonHint;
  final bool requireReason;

  const ManagerVoidApprovalDialog({
    super.key,
    required this.currentAccountId,
    required this.currentUserRole,
    this.title = 'Xác nhận hủy món đã nấu',
    this.subtitle =
        'Món này đã được bếp tiếp nhận hoặc chế biến. Vui lòng nhập lý do để tránh thất thoát nguyên liệu.',
    this.reasonLabel = 'Lý do (bắt buộc) *',
    this.reasonHint = 'VD: Khách đổi ý sớm / Phục vụ bấm nhầm...',
    this.requireReason = true,
  });

  static Future<ManagerApprovalResult?> show(
    BuildContext context, {
    required int currentAccountId,
    required int currentUserRole,
    String title = 'Xác nhận hủy món đã nấu',
    String subtitle =
        'Món này đã được bếp tiếp nhận hoặc chế biến. Vui lòng nhập lý do để tránh thất thoát nguyên liệu.',
    String reasonLabel = 'Lý do (bắt buộc) *',
    String reasonHint = 'VD: Khách đổi ý sớm / Phục vụ bấm nhầm...',
    bool requireReason = true,
  }) {
    return showDialog<ManagerApprovalResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ManagerVoidApprovalDialog(
        currentAccountId: currentAccountId,
        currentUserRole: currentUserRole,
        title: title,
        subtitle: subtitle,
        reasonLabel: reasonLabel,
        reasonHint: reasonHint,
        requireReason: requireReason,
      ),
    );
  }

  @override
  State<ManagerVoidApprovalDialog> createState() =>
      _ManagerVoidApprovalDialogState();
}

class _ManagerVoidApprovalDialogState extends State<ManagerVoidApprovalDialog> {
  final _reasonCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  bool _obscurePwd = true;
  bool _isVerifying = false;
  String? _errorText;

  bool get _isManagerOrOwner =>
      widget.currentUserRole == AppConstants.roleOwner ||
      widget.currentUserRole == AppConstants.roleManager;

  @override
  void dispose() {
    _reasonCtrl.dispose();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final reason = _reasonCtrl.text.trim();
    if (widget.requireReason && reason.isEmpty) {
      setState(() => _errorText = 'Vui lòng nhập lý do thực hiện.');
      return;
    }

    if (_isManagerOrOwner) {
      Navigator.pop<ManagerApprovalResult>(
        context,
        (reason: reason, managerAccountId: widget.currentAccountId),
      );
      return;
    }

    final username = _usernameCtrl.text.trim();
    final password = _passwordCtrl.text;
    if (username.isEmpty || password.isEmpty) {
      setState(
        () => _errorText = 'Cần tài khoản & mật khẩu Quản lý để phê duyệt.',
      );
      return;
    }

    setState(() {
      _isVerifying = true;
      _errorText = null;
    });

    try {
      final rpcRes = await Supabase.instance.client.rpc(
        'login_account',
        params: {'p_username': username, 'p_password': password},
      );
      Map<String, dynamic>? acc;
      if (rpcRes is Map<String, dynamic> && rpcRes['AccountId'] != null) {
        acc = rpcRes;
      } else if (rpcRes is List && rpcRes.isNotEmpty) {
        acc = Map<String, dynamic>.from(rpcRes.first as Map);
      }

      if (acc == null || acc['AccountId'] == null) {
        if (!mounted) return;
        setState(() {
          _isVerifying = false;
          _errorText = 'Sai tài khoản hoặc mật khẩu Quản lý.';
        });
        return;
      }

      final role = (acc['Role'] as num?)?.toInt() ?? -1;
      final isActive = acc['IsActive'] != false;
      if (!isActive ||
          (role != AppConstants.roleOwner && role != AppConstants.roleManager)) {
        if (!mounted) return;
        setState(() {
          _isVerifying = false;
          _errorText = 'Tài khoản này không có quyền Quản lý / Chủ quán.';
        });
        return;
      }

      final managerId = (acc['AccountId'] as num).toInt();
      if (!mounted) return;
      Navigator.pop<ManagerApprovalResult>(
        context,
        (reason: reason, managerAccountId: managerId),
      );
    } on PostgrestException catch (pe) {
      if (!mounted) return;
      setState(() {
        _isVerifying = false;
        _errorText = pe.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isVerifying = false;
        _errorText = 'Không thể xác thực Quản lý: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.verified_user_rounded, color: AppColors.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.title,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.subtitle,
              style: const TextStyle(fontSize: 13, color: Colors.black54),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _reasonCtrl,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: widget.reasonLabel,
                hintText: widget.reasonHint,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            if (!_isManagerOrOwner) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF7ED),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFFDBA74)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Xác thực Quản lý / Chủ quán:',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFFC2410C),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _usernameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Tên đăng nhập Quản lý',
                        border: OutlineInputBorder(),
                        isDense: true,
                        filled: true,
                        fillColor: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _passwordCtrl,
                      obscureText: _obscurePwd,
                      decoration: InputDecoration(
                        labelText: 'Mật khẩu Quản lý',
                        border: const OutlineInputBorder(),
                        isDense: true,
                        filled: true,
                        fillColor: Colors.white,
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscurePwd
                                ? Icons.visibility_off
                                : Icons.visibility,
                            size: 18,
                          ),
                          onPressed: () =>
                              setState(() => _obscurePwd = !_obscurePwd),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (_errorText != null) ...[
              const SizedBox(height: 10),
              Text(
                _errorText!,
                style: const TextStyle(
                  color: AppColors.error,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isVerifying ? null : () => Navigator.pop(context),
          child: const Text('Quay lại'),
        ),
        ElevatedButton(
          onPressed: _isVerifying ? null : _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.error,
            foregroundColor: Colors.white,
          ),
          child: _isVerifying
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('Xác nhận'),
        ),
      ],
    );
  }
}
