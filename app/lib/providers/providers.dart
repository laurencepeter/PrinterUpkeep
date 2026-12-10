import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/api_client.dart';
import '../models/models.dart';

final apiProvider = Provider<ApiClient>((ref) => ApiClient());

// --- Theme ------------------------------------------------------------------

final themeModeProvider = StateNotifierProvider<ThemeModeNotifier, bool>((ref) => ThemeModeNotifier());

class ThemeModeNotifier extends StateNotifier<bool> {
  ThemeModeNotifier() : super(false) {
    SharedPreferences.getInstance().then((p) => state = p.getBool('darkMode') ?? false);
  }

  Future<void> toggle() async {
    state = !state;
    (await SharedPreferences.getInstance()).setBool('darkMode', state);
  }
}

// --- Auth --------------------------------------------------------------------

class AuthState {
  const AuthState({this.user, this.loading = false, this.error});
  final AuthUser? user;
  final bool loading;
  final String? error;

  bool get isLoggedIn => user != null;
}

final authProvider = StateNotifierProvider<AuthNotifier, AuthState>((ref) {
  return AuthNotifier(ref.read(apiProvider));
});

class AuthNotifier extends StateNotifier<AuthState> {
  AuthNotifier(this._api) : super(const AuthState()) {
    _restore();
  }

  final ApiClient _api;

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('token');
    if (token == null) return;
    _api.token = token;
    try {
      final me = await _api.get('/api/auth/me');
      state = AuthState(
        user: AuthUser(
          id: me['id'],
          username: me['username'],
          fullName: me['full_name'] ?? '',
          role: me['role'] ?? 'viewer',
        ),
      );
    } catch (_) {
      _api.token = null;
      prefs.remove('token');
    }
  }

  Future<void> login(String username, String password) async {
    state = const AuthState(loading: true);
    try {
      final data = await _api.post('/api/auth/login', body: {'username': username, 'password': password});
      _api.token = data['token'];
      (await SharedPreferences.getInstance()).setString('token', data['token']);
      state = AuthState(user: AuthUser.fromJson(data['user']));
    } catch (e) {
      state = AuthState(error: ApiClient.errorMessage(e));
    }
  }

  /// Finish single sign-on: swap the one-time code from the SSO redirect for
  /// an API token.
  Future<void> loginWithSsoCode(String code) async {
    state = const AuthState(loading: true);
    try {
      final data = await _api.post('/api/auth/oidc/exchange', body: {'code': code});
      _api.token = data['token'];
      (await SharedPreferences.getInstance()).setString('token', data['token']);
      state = AuthState(user: AuthUser.fromJson(data['user']));
    } catch (e) {
      state = AuthState(error: ApiClient.errorMessage(e));
    }
  }

  /// Show an error on the login screen (e.g. one reported by the SSO redirect).
  void showError(String message) => state = AuthState(error: message);

  Future<void> logout() async {
    _api.token = null;
    (await SharedPreferences.getInstance()).remove('token');
    state = const AuthState();
  }
}

/// Sign-in options offered by the server: password and/or SSO.
class LoginProviders {
  const LoginProviders({required this.local, this.ssoLabel});
  final bool local;
  final String? ssoLabel;
}

final loginProvidersProvider = FutureProvider<LoginProviders>((ref) async {
  try {
    final data = await ref.read(apiProvider).get('/api/auth/providers');
    final sso = data['sso'];
    return LoginProviders(
      local: data['local'] != false,
      ssoLabel: sso is Map ? '${sso['label'] ?? 'Sign in with SSO'}' : null,
    );
  } catch (_) {
    // Older API or network hiccup: fall back to the password form.
    return const LoginProviders(local: true);
  }
});

// --- Lookups (dropdown data) --------------------------------------------------

final workflowStagesProvider = FutureProvider<List<WorkflowStage>>((ref) async {
  ref.watch(authProvider);
  final data = await ref.read(apiProvider).get('/api/lookups/workflow-stages');
  return (data as List).map((e) => WorkflowStage.fromJson(e)).toList();
});

final issueCategoriesProvider = FutureProvider<List<IssueCategory>>((ref) async {
  ref.watch(authProvider);
  final data = await ref.read(apiProvider).get('/api/lookups/issue-categories');
  return (data as List).map((e) => IssueCategory.fromJson(e)).toList();
});

final departmentsProvider = FutureProvider<List<Department>>((ref) async {
  ref.watch(authProvider);
  final data = await ref.read(apiProvider).get('/api/departments');
  return (data as List).map((e) => Department.fromJson(e)).toList();
});

final vendorsProvider = FutureProvider<List<Vendor>>((ref) async {
  ref.watch(authProvider);
  final data = await ref.read(apiProvider).get('/api/vendors');
  return (data as List).map((e) => Vendor.fromJson(e)).toList();
});

final printersProvider = FutureProvider<List<Printer>>((ref) async {
  ref.watch(authProvider);
  final data = await ref.read(apiProvider).get('/api/printers');
  return (data as List).map((e) => Printer.fromJson(e)).toList();
});

/// A single printer's consumables catalogue (toners/drums/parts), used by the
/// ticket form so the reporter simply ticks which colour(s)/parts to replace.
final printerConsumablesProvider =
    FutureProvider.family<List<PrinterConsumable>, String>((ref, printerId) async {
  ref.watch(authProvider);
  final data = await ref.read(apiProvider).get('/api/printers/$printerId/consumables');
  return (data as List).map((e) => PrinterConsumable.fromJson(e)).toList();
});

final usersProvider = FutureProvider<List<UserAccount>>((ref) async {
  ref.watch(authProvider);
  final data = await ref.read(apiProvider).get('/api/users');
  return (data as List).map((e) => UserAccount.fromJson(e)).toList();
});

// --- Tickets -------------------------------------------------------------------

class TicketFilters {
  const TicketFilters({
    this.search,
    this.status,
    this.departmentId,
    this.vendorId,
    this.priority,
    this.printerType,
    this.printerId,
    this.printerLabel,
    this.assignedTo,
    this.dateFrom,
    this.dateTo,
    this.openOnly = false,
    this.page = 1,
  });

  final String? search;
  final String? status;
  final String? departmentId;
  final String? vendorId;
  final String? priority;
  final String? printerType;
  final String? printerId;
  final String? printerLabel; // display-only, for the active-filter chip
  final String? assignedTo;
  final String? dateFrom;
  final String? dateTo;
  final bool openOnly;
  final int page;

  TicketFilters copyWith({
    String? Function()? search,
    String? Function()? status,
    String? Function()? departmentId,
    String? Function()? vendorId,
    String? Function()? priority,
    String? Function()? printerType,
    String? Function()? printerId,
    String? Function()? printerLabel,
    String? Function()? assignedTo,
    String? Function()? dateFrom,
    String? Function()? dateTo,
    bool? openOnly,
    int? page,
  }) =>
      TicketFilters(
        search: search != null ? search() : this.search,
        status: status != null ? status() : this.status,
        departmentId: departmentId != null ? departmentId() : this.departmentId,
        vendorId: vendorId != null ? vendorId() : this.vendorId,
        priority: priority != null ? priority() : this.priority,
        printerType: printerType != null ? printerType() : this.printerType,
        printerId: printerId != null ? printerId() : this.printerId,
        printerLabel: printerLabel != null ? printerLabel() : this.printerLabel,
        assignedTo: assignedTo != null ? assignedTo() : this.assignedTo,
        dateFrom: dateFrom != null ? dateFrom() : this.dateFrom,
        dateTo: dateTo != null ? dateTo() : this.dateTo,
        openOnly: openOnly ?? this.openOnly,
        page: page ?? this.page,
      );

  Map<String, dynamic> toQuery() => {
        if (search?.isNotEmpty == true) 'search': search,
        if (status != null) 'status': status,
        if (departmentId != null) 'department_id': departmentId,
        if (vendorId != null) 'vendor_id': vendorId,
        if (priority != null) 'priority': priority,
        if (printerType != null) 'printer_type': printerType,
        if (printerId != null) 'printer_id': printerId,
        if (assignedTo != null) 'assigned_to': assignedTo,
        if (dateFrom != null) 'date_from': dateFrom,
        if (dateTo != null) 'date_to': dateTo,
        if (openOnly) 'open_only': 'true',
        'page': page,
        'page_size': 25,
      };
}

final ticketFiltersProvider = StateProvider<TicketFilters>((ref) => const TicketFilters());

final ticketsProvider = FutureProvider<TicketPage>((ref) async {
  ref.watch(authProvider);
  final filters = ref.watch(ticketFiltersProvider);
  final data = await ref.read(apiProvider).get('/api/tickets', query: filters.toQuery());
  return TicketPage.fromJson(data);
});

final ticketDetailProvider = FutureProvider.family<TicketDetail, String>((ref, id) async {
  ref.watch(authProvider);
  final data = await ref.read(apiProvider).get('/api/tickets/$id');
  return TicketDetail.fromJson(data);
});

// --- Dashboard / notifications ---------------------------------------------------

final dashboardProvider = FutureProvider<DashboardData>((ref) async {
  ref.watch(authProvider);
  final data = await ref.read(apiProvider).get('/api/dashboard');
  return DashboardData.fromJson(data);
});

final notificationsProvider = FutureProvider<List<AppNotification>>((ref) async {
  ref.watch(authProvider);
  final data = await ref.read(apiProvider).get('/api/notifications', query: {'unread_only': 'true'});
  return (data as List).map((e) => AppNotification.fromJson(e)).toList();
});

// --- Audit log --------------------------------------------------------------

/// Filters for the admin audit-log viewer.
class AuditFilters {
  const AuditFilters({this.entityType, this.action, this.page = 1});

  final String? entityType;
  final String? action; // filtered client-side; kept here for future use
  final int page;

  AuditFilters copyWith({String? Function()? entityType, String? Function()? action, int? page}) =>
      AuditFilters(
        entityType: entityType != null ? entityType() : this.entityType,
        action: action != null ? action() : this.action,
        page: page ?? this.page,
      );
}

final auditFiltersProvider = StateProvider<AuditFilters>((ref) => const AuditFilters());

// --- Executive summary ------------------------------------------------------

/// Consolidated executive KPIs + supporting breakdowns for justifying ICT
/// resourcing. Raw JSON from /api/reports/executive/summary.
final executiveSummaryProvider = FutureProvider<Map<String, dynamic>>((ref) async {
  ref.watch(authProvider);
  final data = await ref.read(apiProvider).get('/api/reports/executive/summary');
  return data as Map<String, dynamic>;
});

final auditLogProvider = FutureProvider<AuditLogPage>((ref) async {
  ref.watch(authProvider);
  final f = ref.watch(auditFiltersProvider);
  final data = await ref.read(apiProvider).get('/api/audit-logs', query: {
    if (f.entityType != null) 'entity_type': f.entityType,
    'page': f.page,
    'page_size': 50,
  });
  return AuditLogPage.fromJson(data);
});
