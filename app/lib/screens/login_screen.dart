import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher_string.dart';
import '../core/api_client.dart';
import '../providers/providers.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key, this.ssoCode, this.ssoError});

  /// One-time code from the SSO redirect (`/login?sso_code=…`).
  final String? ssoCode;

  /// Error reported by the SSO redirect (`/login?sso_error=…`).
  final String? ssoError;

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  bool _redirecting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final code = widget.ssoCode;
      final error = widget.ssoError;
      if (code != null || error != null) {
        // Drop the code/error from the address bar so it can't be reused or
        // bookmarked.
        context.go('/login');
      }
      if (code != null && code.isNotEmpty) {
        ref.read(authProvider.notifier).loginWithSsoCode(code);
      } else if (error != null && error.isNotEmpty) {
        ref.read(authProvider.notifier).showError(error);
      }
    });
  }

  void _submit() {
    if (_formKey.currentState?.validate() ?? false) {
      ref.read(authProvider.notifier).login(_username.text.trim(), _password.text);
    }
  }

  Future<void> _sso() async {
    setState(() => _redirecting = true);
    // Same tab: the identity provider redirects back to /login when done.
    await launchUrlString('${ApiClient.baseUrl}/api/auth/oidc/login', webOnlyWindowName: '_self');
  }

  Widget _signInLabel(AuthState auth) => auth.loading && !_redirecting
      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
      : const Text('Sign In');

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authProvider);
    final providers = ref.watch(loginProvidersProvider);
    final scheme = Theme.of(context).colorScheme;
    final busy = auth.loading || _redirecting;

    final local = providers.valueOrNull?.local ?? true;
    final ssoLabel = providers.valueOrNull?.ssoLabel;

    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(Icons.print, size: 56, color: scheme.primary),
                      const SizedBox(height: 12),
                      Text('ICT Printer Upkeep',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineSmall),
                      Text('Procurement & Repair Tracking',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall),
                      const SizedBox(height: 24),
                      if (ssoLabel != null) ...[
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(48),
                            backgroundColor: const Color(0xFFFD4B2D), // Authentik orange
                            foregroundColor: Colors.white,
                          ),
                          icon: _redirecting
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Icon(Icons.verified_user_outlined),
                          label: Text(ssoLabel, style: const TextStyle(fontWeight: FontWeight.w600)),
                          onPressed: busy ? null : _sso,
                        ),
                        if (local)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 18),
                            child: Row(children: [
                              const Expanded(child: Divider()),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 10),
                                child: Text('or sign in with a password',
                                    style: Theme.of(context).textTheme.labelSmall),
                              ),
                              const Expanded(child: Divider()),
                            ]),
                          ),
                      ],
                      if (local) ...[
                        TextFormField(
                          controller: _username,
                          decoration:
                              const InputDecoration(labelText: 'Username', prefixIcon: Icon(Icons.person)),
                          validator: (v) => (v == null || v.isEmpty) ? 'Required' : null,
                          onFieldSubmitted: (_) => _submit(),
                          autofocus: ssoLabel == null,
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _password,
                          obscureText: true,
                          decoration:
                              const InputDecoration(labelText: 'Password', prefixIcon: Icon(Icons.lock)),
                          validator: (v) => (v == null || v.isEmpty) ? 'Required' : null,
                          onFieldSubmitted: (_) => _submit(),
                        ),
                        const SizedBox(height: 20),
                      ],
                      if (auth.error != null)
                        Padding(
                          padding: EdgeInsets.only(bottom: 12, top: local ? 0 : 16),
                          child: Text(auth.error!, style: TextStyle(color: scheme.error)),
                        ),
                      if (local)
                        // With SSO on offer, the password button steps back visually.
                        ssoLabel != null
                            ? OutlinedButton(onPressed: busy ? null : _submit, child: _signInLabel(auth))
                            : FilledButton(onPressed: busy ? null : _submit, child: _signInLabel(auth)),
                      if (!local && ssoLabel == null && providers.hasValue)
                        const Text('No sign-in method is configured. Contact your administrator.',
                            textAlign: TextAlign.center),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
