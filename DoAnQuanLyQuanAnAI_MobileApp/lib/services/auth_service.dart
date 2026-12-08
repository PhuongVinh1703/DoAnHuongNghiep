import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:doanquanlyquananai_mobileapp/config/app_config.dart';
import 'package:doanquanlyquananai_mobileapp/config/constants.dart';
import 'package:doanquanlyquananai_mobileapp/models/auth/login_response.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:doanquanlyquananai_mobileapp/core/utils/error_handler.dart';

class AuthService extends ChangeNotifier {
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  final _db = Supabase.instance.client;
  final List<VoidCallback> _logoutListeners = <VoidCallback>[];
  static final RegExp _emailRegex = RegExp(
    r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
  );
  static final RegExp _signedSessionTokenRegex = RegExp(
    r'^\d+\.\d+\.[0-9a-fA-F]{64}$',
  );

  /// Kiểm tra token có đúng định dạng phiên ký HMAC-SHA256 từ máy chủ (`<id>.<exp>.<hex64>`) không.
  static bool isSignedAppSessionToken(String? token) {
    if (token == null) return false;
    return _signedSessionTokenRegex.hasMatch(token.trim());
  }

  /// Gắn hoặc gỡ header `x-app-session` trên toàn bộ SupabaseClient (REST, RPC, Storage, Realtime).
  void _applySessionHeader(String? token) {
    try {
      if (isSignedAppSessionToken(token)) {
        final clean = token!.trim();
        _db.headers = {
          'x-app-session': clean,
          'X-Client-Info': 'supabase-flutter;app_session=$clean',
        };
      } else if (token == null) {
        _db.headers = const {};
      }
    } catch (_) {
      // Bỏ qua trong môi trường unit test chưa khởi tạo đầy đủ SupabaseClient
    }
  }

  LoginResponse? _currentUser;
  bool _isLoading = false;
  String? _errorMessage;

  LoginResponse? get currentUser => _currentUser;
  bool get isLoading => _isLoading;
  bool get isLoggedIn => _currentUser != null;
  String? get errorMessage => _errorMessage;

  void addLogoutListener(VoidCallback listener) {
    if (!_logoutListeners.contains(listener)) {
      _logoutListeners.add(listener);
    }
  }

  void removeLogoutListener(VoidCallback listener) {
    _logoutListeners.remove(listener);
  }

  Future<void> _persistUserSession(LoginResponse user) async {
    await _storage.write(key: AppConstants.tokenKey, value: user.token);
    await _storage.write(
      key: AppConstants.userIdKey,
      value: user.accountId.toString(),
    );
    await _storage.write(
      key: AppConstants.userRoleKey,
      value: user.role.toString(),
    );
    await _storage.write(key: AppConstants.userNameKey, value: user.username);
    await _storage.write(key: AppConstants.fullNameKey, value: user.fullName);
    if (user.branchId != null) {
      await _storage.write(
        key: AppConstants.branchIdKey,
        value: user.branchId.toString(),
      );
    } else {
      await _storage.delete(key: AppConstants.branchIdKey);
    }
    if (user.avatar != null && user.avatar!.isNotEmpty) {
      await _storage.write(key: 'user_avatar', value: user.avatar);
    } else {
      await _storage.delete(key: 'user_avatar');
    }
  }

  bool _isMissingRpcError(PostgrestException pe) {
    final msg = pe.message.toLowerCase();
    return pe.code == 'PGRST202' ||
        pe.code == '42883' ||
        pe.code == '404' ||
        msg.contains('could not find the function') ||
        msg.contains('does not exist');
  }

  Future<bool> _checkUsernameExists(String username) async {
    try {
      final res = await _db.rpc(
        'check_username_exists',
        params: {'p_username': username},
      );
      if (res is bool) return res;
    } on PostgrestException catch (pe) {
      if (!_isMissingRpcError(pe)) rethrow;
    }
    final exist = await _db
        .from('Accounts')
        .select('AccountId')
        .eq('Username', username)
        .maybeSingle();
    return exist != null;
  }

  Future<bool> _checkActiveEmailExists(String email) async {
    try {
      final res = await _db.rpc(
        'check_active_email_exists',
        params: {'p_email': email},
      );
      if (res is bool) return res;
    } on PostgrestException catch (pe) {
      if (!_isMissingRpcError(pe)) rethrow;
    }
    final acc = await _db
        .from('Accounts')
        .select('AccountId')
        .ilike('Email', email)
        .eq('IsActive', true)
        .maybeSingle();
    return acc != null;
  }

  Future<bool> login(String username, String password) async {
    final cleanUsername = username.trim();
    if (cleanUsername.isEmpty || password.isEmpty) {
      _errorMessage = 'Vui lòng nhập đầy đủ tên đăng nhập và mật khẩu.';
      notifyListeners();
      return false;
    }

    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      Map<String, dynamic>? verifiedAccount;

      // 1. Ưu tiên gọi RPC xác thực phía server (tuyệt đối không kéo PasswordHash về client)
      try {
        final rpcRes = await _db.rpc(
          'login_account',
          params: {'p_username': cleanUsername, 'p_password': password},
        );
        if (rpcRes is Map<String, dynamic> && rpcRes['AccountId'] != null) {
          verifiedAccount = rpcRes;
        } else if (rpcRes is List && rpcRes.isNotEmpty) {
          verifiedAccount = Map<String, dynamic>.from(rpcRes.first as Map);
        }
      } on PostgrestException catch (pe) {
        if (!_isMissingRpcError(pe)) {
          _errorMessage = pe.message;
          _isLoading = false;
          notifyListeners();
          return false;
        }
        if (AppConfig.strictServerAuth) {
          _errorMessage =
              'Hệ thống yêu cầu kích hoạt RPC login_account trên máy chủ.';
          _isLoading = false;
          notifyListeners();
          return false;
        }
        debugPrint(
          '⚠️ RPC login_account chưa có trên server, dùng fallback debug.',
        );
      }

      // 2. Fallback chỉ dùng ở môi trường Debug khi DB chưa apply migration login_account
      if (verifiedAccount == null) {
        final rows = await _db
            .from('Accounts')
            .select(
              'AccountId, Username, FullName, Role, BranchId, Avatar, Email, IsActive, PasswordHash',
            )
            .eq('Username', cleanUsername)
            .eq('IsActive', true)
            .limit(1);

        if (rows.isEmpty) {
          _errorMessage = 'Tài khoản không tồn tại hoặc đã bị khóa.';
          _isLoading = false;
          notifyListeners();
          return false;
        }

        final account = rows.first;
        final storedHash = account['PasswordHash'] as String? ?? '';
        final verifyResult = await _db.rpc('verify_password', params: {
          'plain_password': password,
          'hashed_password': storedHash,
        });

        if (verifyResult != true) {
          _errorMessage = 'Mật khẩu không đúng.';
          _isLoading = false;
          notifyListeners();
          return false;
        }

        // Loại bỏ PasswordHash ngay khỏi map trên bộ nhớ client
        verifiedAccount = Map<String, dynamic>.from(account)
          ..remove('PasswordHash');
      }

      // 3. Ưu tiên token ký HMAC-SHA256 từ máy chủ (`login_account`) để đi qua Strict RLS ngay cả khi không có auth.users
      final serverSignedToken = verifiedAccount['SessionToken']?.toString().trim();
      String sessionToken = isSignedAppSessionToken(serverSignedToken)
          ? serverSignedToken!
          : 'supabase-session-${verifiedAccount['AccountId']}';
      if (isSignedAppSessionToken(serverSignedToken)) {
        _applySessionHeader(serverSignedToken);
      }

      // Đồng bộ thêm phiên Supabase Auth JWT nếu tài khoản có Email trùng khớp trên auth.users
      final accountEmail = verifiedAccount['Email']?.toString().trim();
      if (accountEmail != null && _emailRegex.hasMatch(accountEmail)) {
        try {
          final authRes = await _db.auth.signInWithPassword(
            email: accountEmail,
            password: password,
          );
          if (authRes.session?.accessToken != null) {
            if (!isSignedAppSessionToken(sessionToken)) {
              sessionToken = authRes.session!.accessToken;
            }
            try {
              await _db.rpc(
                'link_account_auth_user',
                params: {'p_account_id': verifiedAccount['AccountId']},
              );
            } catch (_) {}
          }
        } catch (_) {
          // Tài khoản nội bộ tạo trực tiếp trong bảng Accounts có thể chưa có bản ghi auth.users
        }
      }

      _currentUser = LoginResponse(
        token: sessionToken,
        accountId: (verifiedAccount['AccountId'] as num).toInt(),
        username: (verifiedAccount['Username'] ?? cleanUsername).toString(),
        fullName: (verifiedAccount['FullName'] ?? '').toString(),
        role: (verifiedAccount['Role'] as num).toInt(),
        branchId: (verifiedAccount['BranchId'] as num?)?.toInt(),
        avatar: verifiedAccount['Avatar'] as String?,
      );

      await _persistUserSession(_currentUser!);

      _isLoading = false;
      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = ErrorHandler.formatError(e);
      _isLoading = false;
      notifyListeners();
      return false;
    }
  }

  /// Đăng xuất — xóa phiên Supabase Auth, xóa header phiên RLS, xóa SecureStorage và reset toàn bộ Provider đã đăng ký
  Future<void> logout() async {
    _applySessionHeader(null);
    try {
      await _db.auth.signOut();
    } catch (_) {}
    await _storage.deleteAll();
    _currentUser = null;
    _errorMessage = null;
    _isLoading = false;
    for (final listener in List<VoidCallback>.from(_logoutListeners)) {
      try {
        listener();
      } catch (_) {}
    }
    notifyListeners();
  }

  /// Kiểm tra token đã lưu và xác thực lại trạng thái tài khoản từ DB (IsActive, Role, BranchId)
  Future<bool> tryAutoLogin() async {
    final token = await _storage.read(key: AppConstants.tokenKey);
    if (token == null || token.isEmpty) return false;

    final accountIdStr = await _storage.read(key: AppConstants.userIdKey);
    final roleStr = await _storage.read(key: AppConstants.userRoleKey);
    final username = await _storage.read(key: AppConstants.userNameKey);
    final fullName = await _storage.read(key: AppConstants.fullNameKey);
    final branchIdStr = await _storage.read(key: AppConstants.branchIdKey);
    final avatar = await _storage.read(key: 'user_avatar');

    final parsedAccountId =
        accountIdStr != null ? int.tryParse(accountIdStr) : null;
    final parsedRole = roleStr != null ? int.tryParse(roleStr) : null;
    final parsedBranchId =
        branchIdStr != null ? int.tryParse(branchIdStr) : null;

    if (parsedAccountId == null ||
        parsedRole == null ||
        username == null ||
        fullName == null) {
      // Dữ liệu cache bị hỏng hoặc thiếu -> dọn sạch tránh treo app ở Splash
      await _storage.deleteAll();
      return false;
    }

    // Nếu máy đang giữ token legacy chưa có chữ ký HMAC và không có phiên Supabase Auth JWT,
    // yêu cầu đăng nhập lại 1 lần để nhận SessionToken hợp lệ cho Strict RLS.
    final hasSignedToken = isSignedAppSessionToken(token);
    if (!hasSignedToken && _db.auth.currentSession == null) {
      await logout();
      return false;
    }
    if (hasSignedToken) {
      _applySessionHeader(token);
    }

    // Đối chiếu với server qua RPC get_account_session_status (fallback bảng Accounts không đọc PasswordHash)
    try {
      Map<String, dynamic>? row;
      try {
        final rpcRow = await _db.rpc(
          'get_account_session_status',
          params: {'p_account_id': parsedAccountId},
        );
        if (rpcRow is Map<String, dynamic>) {
          row = rpcRow;
        } else if (rpcRow is List && rpcRow.isNotEmpty) {
          row = Map<String, dynamic>.from(rpcRow.first as Map);
        }
      } on PostgrestException catch (pe) {
        if (!_isMissingRpcError(pe)) rethrow;
        row = await _db
            .from('Accounts')
            .select(
              'AccountId, Username, FullName, Role, BranchId, Avatar, IsActive',
            )
            .eq('AccountId', parsedAccountId)
            .maybeSingle();
      }

      if (row == null || row['IsActive'] != true) {
        await logout();
        return false;
      }

      _currentUser = LoginResponse(
        token: hasSignedToken
            ? token
            : (_db.auth.currentSession?.accessToken ?? token),
        accountId: (row['AccountId'] as num).toInt(),
        username: (row['Username'] ?? username).toString(),
        fullName: (row['FullName'] ?? fullName).toString(),
        role: (row['Role'] as num).toInt(),
        branchId: (row['BranchId'] as num?)?.toInt(),
        avatar: row['Avatar'] as String?,
      );
      await _persistUserSession(_currentUser!);
      notifyListeners();
      return true;
    } catch (_) {
      // Nếu mất mạng tạm thời khi mở app, dùng thông tin đã parse an toàn từ cache
      _currentUser = LoginResponse(
        token: token,
        accountId: parsedAccountId,
        username: username,
        fullName: fullName,
        role: parsedRole,
        branchId: parsedBranchId,
        avatar: avatar,
      );
      notifyListeners();
      return true;
    }
  }

  /// Đổi mật khẩu (qua RPC)
  Future<bool> changePassword({
    required int accountId,
    required String oldPassword,
    required String newPassword,
  }) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      await _db.rpc('change_account_password', params: {
        'p_account_id':   accountId,
        'p_old_password': oldPassword,
        'p_new_password': newPassword,
      });
      _isLoading = false;
      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = ErrorHandler.formatError(e);
      _isLoading = false;
      notifyListeners();
      return false;
    }
  }

  /// Xác thực mã OTP bằng cách thử qua các loại (signup, magiclink, recovery) để đảm bảo tương thích mọi template
  Future<bool> verifyOtp(String email, String token) async {
    try {
      final res = await _db.auth.verifyOTP(
        email: email,
        token: token,
        type: OtpType.signup,
      );
      if (res.user != null) return true;
    } catch (_) {}

    try {
      final res = await _db.auth.verifyOTP(
        email: email,
        token: token,
        type: OtpType.magiclink,
      );
      if (res.user != null) return true;
    } catch (_) {}

    try {
      final res = await _db.auth.verifyOTP(
        email: email,
        token: token,
        type: OtpType.recovery,
      );
      if (res.user != null) return true;
    } catch (_) {}

    return false;
  }

  /// Đăng ký tài khoản khách mới kèm xác thực OTP bắt buộc
  Future<bool> register({
    required String fullName,
    required String username,
    required String password,
    String? phone,
    String? email,
    required String otp,
  }) async {
    final cleanUsername = username.trim();
    final cleanEmail = email?.trim() ?? '';
    final cleanOtp = otp.trim();

    if (cleanEmail.isEmpty || !_emailRegex.hasMatch(cleanEmail)) {
      _errorMessage = 'Vui lòng nhập địa chỉ Email hợp lệ để xác thực OTP.';
      notifyListeners();
      return false;
    }
    if (cleanOtp.isEmpty) {
      _errorMessage = 'Vui lòng nhập mã xác thực OTP.';
      notifyListeners();
      return false;
    }

    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      // 1. Kiểm tra xem username đã tồn tại chưa (ưu tiên RPC)
      final exists = await _checkUsernameExists(cleanUsername);
      if (exists) {
        _errorMessage = 'Tên đăng nhập đã tồn tại.';
        _isLoading = false;
        notifyListeners();
        return false;
      }

      // 2. Xác thực mã OTP bắt buộc và kiểm tra phiên JWT khớp đúng Email
      final otpValid = await verifyOtp(cleanEmail, cleanOtp);
      final verifiedEmail = _db.auth.currentUser?.email?.trim().toLowerCase();
      if (!otpValid || verifiedEmail != cleanEmail.toLowerCase()) {
        _errorMessage = 'Mã OTP không chính xác hoặc đã hết hạn.';
        _isLoading = false;
        notifyListeners();
        return false;
      }

      // 3. Gọi RPC register_customer ngay trong phiên JWT vừa xác thực
      await _db.rpc('register_customer', params: {
        'p_username': cleanUsername,
        'p_password': password,
        'p_fullname': fullName.trim(),
        'p_phone': phone?.trim() ?? '',
        'p_email': cleanEmail,
      });

      _isLoading = false;
      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = ErrorHandler.formatError(e);
      _isLoading = false;
      notifyListeners();
      return false;
    } finally {
      try {
        if (!_isLoggedInSafe) {
          await _db.auth.signOut();
        }
      } catch (_) {}
    }
  }

  bool get _isLoggedInSafe => _currentUser != null;

  /// Gửi OTP qua Email dùng Supabase Auth SMTP
  Future<bool> sendOtp(String email, {bool forPasswordReset = false}) async {
    final cleanEmail = email.trim();
    if (cleanEmail.isEmpty || !_emailRegex.hasMatch(cleanEmail)) {
      _errorMessage = 'Định dạng Email không hợp lệ.';
      notifyListeners();
      return false;
    }

    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      if (forPasswordReset) {
        // Kiểm tra email có tồn tại và đang hoạt động trong hệ thống trước khi gửi OTP khôi phục
        final exists = await _checkActiveEmailExists(cleanEmail);
        if (!exists) {
          _errorMessage = 'Không tìm thấy tài khoản hoạt động gắn với Email này.';
          _isLoading = false;
          notifyListeners();
          return false;
        }
      }

      await _db.auth.signInWithOtp(
        email: cleanEmail,
        shouldCreateUser: true,
      );
      _isLoading = false;
      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = ErrorHandler.formatError(e);
      _isLoading = false;
      notifyListeners();
      return false;
    }
  }

  /// Đặt lại mật khẩu bằng OTP (ràng buộc phiên JWT đã xác thực khớp đúng email trước khi gọi RPC)
  Future<bool> resetPassword({
    required String email,
    required String newPassword,
    required String otp,
  }) async {
    final cleanEmail = email.trim();
    final cleanOtp = otp.trim();

    if (cleanEmail.isEmpty || !_emailRegex.hasMatch(cleanEmail)) {
      _errorMessage = 'Định dạng Email không hợp lệ.';
      notifyListeners();
      return false;
    }
    if (cleanOtp.isEmpty) {
      _errorMessage = 'Vui lòng nhập mã OTP.';
      notifyListeners();
      return false;
    }
    if (newPassword.length < 6) {
      _errorMessage = 'Mật khẩu mới phải từ 6 ký tự trở lên.';
      notifyListeners();
      return false;
    }

    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      // 1. Đảm bảo email thuộc tài khoản hợp lệ
      final exists = await _checkActiveEmailExists(cleanEmail);
      if (!exists) {
        _errorMessage = 'Không tìm thấy tài khoản hoạt động gắn với Email này.';
        _isLoading = false;
        notifyListeners();
        return false;
      }

      // 2. Xác thực OTP và kiểm tra phiên JWT Supabase Auth khớp đúng email
      final otpValid = await verifyOtp(cleanEmail, cleanOtp);
      final activeSession = _db.auth.currentSession;
      final sessionEmail = _db.auth.currentUser?.email?.trim().toLowerCase();
      if (!otpValid ||
          activeSession == null ||
          sessionEmail != cleanEmail.toLowerCase()) {
        _errorMessage = 'Mã OTP không chính xác hoặc phiên xác thực không hợp lệ.';
        _isLoading = false;
        notifyListeners();
        return false;
      }

      // 3. Gọi RPC reset_account_password với header JWT của phiên OTP vừa xác thực
      await _db.rpc('reset_account_password', params: {
        'p_email': cleanEmail,
        'p_new_password': newPassword,
      });

      _isLoading = false;
      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = ErrorHandler.formatError(e);
      _isLoading = false;
      notifyListeners();
      return false;
    } finally {
      try {
        if (!_isLoggedInSafe) {
          await _db.auth.signOut();
        }
      } catch (_) {}
    }
  }

  /// Cập nhật tên hiển thị trong cache
  Future<void> updateCachedFullName(String newName) async {
    if (_currentUser != null) {
      _currentUser = LoginResponse(
        token:     _currentUser!.token,
        accountId: _currentUser!.accountId,
        username:  _currentUser!.username,
        fullName:  newName,
        role:      _currentUser!.role,
        branchId:  _currentUser!.branchId,
        avatar:    _currentUser!.avatar,
      );
      await _storage.write(key: AppConstants.fullNameKey, value: newName);
      notifyListeners();
    }
  }

  /// Cập nhật ảnh đại diện trong cache sau khi tải lên Supabase Storage
  Future<void> updateCachedAvatar(String newAvatarUrl) async {
    if (_currentUser != null) {
      _currentUser = LoginResponse(
        token:     _currentUser!.token,
        accountId: _currentUser!.accountId,
        username:  _currentUser!.username,
        fullName:  _currentUser!.fullName,
        role:      _currentUser!.role,
        branchId:  _currentUser!.branchId,
        avatar:    newAvatarUrl,
      );
      await _storage.write(key: 'user_avatar', value: newAvatarUrl);
      notifyListeners();
    }
  }
}
