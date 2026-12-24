// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';

import '../host_name.dart';
import '../state.dart';
import '../strings.dart';
import 'account_security.dart' show TwoFactorSignInDialog;
import 'lan_qr_sign_in.dart';

/// Opens sign-in: full-screen mobile route or a desktop dialog.
Future<void> openLogin(BuildContext context) {
  if (context.or.metrics.isMobileLayout) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const LoginPage()),
    );
  }
  return showOUDialog<void>(context, builder: (_) => const LoginDialog());
}

/// The server shown in settings and the sign-in form.
String serverLabel(S s, AppState g) => g.server.isNotEmpty
    ? g.server
    : (AppState.demoMode ? s.demoServer : s.serverUnset);

/// Sign-in details cross the network in the clear. A bare host means HTTPS.
bool isPlainServer(String address) =>
    address.trimLeft().toLowerCase().startsWith('http://');

bool isServerConnectionFailure(ORClientFailure failure) => switch (failure.code) {
  noServer ||
  ORClientFailure.invalidServer ||
  ORClientFailure.network ||
  ORClientFailure.invalidResponse ||
  'http_404' ||
  'http_502' ||
  'http_503' ||
  'http_504' => true,
  _ => false,
};

/// User-facing text for a client failure, including details when available.
String describeFailure(S s, ORClientFailure e) => switch (e.code) {
  _ when s.reason(e.message) != null => s.reason(e.message)!,
  ORClientFailure.invalidServer => s.invalidServer,
  noServer => s.serverNotSet,
  ORClientFailure.invalidCredentials => s.invalidEmail,
  ORClientFailure.invalidRequest => s.invalidEmailCode,
  ORClientFailure.network =>
    e.cause == null ? s.networkError : '${s.networkError}（${e.cause}）',
  ORClientFailure.expired => s.qrExpired,
  _ when isServerConnectionFailure(e) => s.serverUnexpectedResponse,
  _ => s.loginFailed,
};

enum _LoginMode { signIn, register, reset }

class PasswordChangePage extends StatelessWidget {
  const PasswordChangePage({super.key, required this.email});
  final String email;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Scaffold(
      appBar: ORTopBar.page(title: Text(s.changePassword)),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(ORSpace.lg),
          children: [
            ORCard(child: LoginForm.resetAccount(email: email)),
            const SizedBox(height: ORSpace.md),
            Text(s.resetSignOutHint, style: context.or.text.label),
          ],
        ),
      ),
    );
  }
}

/// Sign-in, registration and password recovery for the self-hosted account.
/// Shared by [LoginPage] and [LoginDialog].
class LoginForm extends StatefulWidget {
  const LoginForm({super.key, required VoidCallback this.onSignedIn}) : accountEmail = null;
  const LoginForm.resetAccount({super.key, required String email})
      : accountEmail = email, onSignedIn = null;
  final String? accountEmail;
  final VoidCallback? onSignedIn;

  @override
  State<LoginForm> createState() => _LoginFormState();
}

class _LoginFormState extends State<LoginForm> {
  late final _email = TextEditingController(text: widget.accountEmail);
  final _emailCode = TextEditingController();
  final _emailCodeFocus = FocusNode();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  late _LoginMode _mode = widget.accountEmail == null ? _LoginMode.signIn : _LoginMode.reset;
  bool _busy = false;
  bool _showServerRecovery = false;
  String? _error;
  String? _notice;
  String? _server;
  final _cooldowns = <(_LoginMode, String), int>{};
  Timer? _cooldownTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final server = AppScope.of(context).server;
    if (_server != null && _server != server) {
      _error = null;
      _notice = null;
      _emailCode.clear();
      _cooldownTimer?.cancel();
      _cooldownTimer = null;
      _cooldowns.clear();
    }
    _server = server;
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _emailCodeFocus.dispose();
    for (final c in [_email, _emailCode, _password, _confirm]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _register => _mode == _LoginMode.register;
  bool get _resetting => _mode == _LoginMode.reset;
  bool get _needsCode => _mode != _LoginMode.signIn;
  String get _address => _email.text.trim().toLowerCase();
  int get _cooldown => _cooldowns[(_mode, _address)] ?? 0;

  bool get _ready =>
      !_busy &&
      (_needsCode
          ? _email.text.trim().isNotEmpty &&
                _emailCode.text.trim().length == 6 &&
                _password.text.runes.length >= minPasswordLength &&
                _password.text.runes.length <= maxPasswordLength &&
                _confirm.text.isNotEmpty
          : _email.text.trim().isNotEmpty && _password.text.isNotEmpty);

  void _startCooldown(_LoginMode mode, String email, int seconds) {
    setState(() => _cooldowns[(mode, email)] = seconds);
    _cooldownTimer ??= Timer.periodic(const Duration(seconds: 1), (timer) {
      setState(() {
        _cooldowns.updateAll((_, remaining) => remaining - 1);
        _cooldowns.removeWhere((_, remaining) => remaining <= 0);
      });
      if (_cooldowns.isEmpty) {
        timer.cancel();
        _cooldownTimer = null;
      }
    });
  }

  void _showError(String message, {bool serverRecovery = false}) => setState(() {
    _error = message;
    _notice = null;
    _showServerRecovery = serverRecovery;
  });

  Future<void> _requestCode() async {
    if (_cooldown > 0 || _busy) return;
    final s = S.of(context);
    final g = AppScope.of(context);
    final mode = _mode;
    if (!g.connected && (_resetting || !AppState.demoMode)) {
      _showError(s.serverNotSet, serverRecovery: true);
      return;
    }
    final email = _address;
    final server = g.server;
    if (!isValidEmail(email)) {
      _showError(s.invalidEmail);
      return;
    }
    setState(() => _error = null);
    final cooldown = await showOUDialog<int>(
      context,
      builder: (_) => _CaptchaDialog(email: email, forReset: mode == _LoginMode.reset),
    );
    if (!mounted || g.server != server || cooldown == null || cooldown <= 0) return;
    _startCooldown(mode, email, cooldown);
    if (_mode != mode || _address != email) return;
    setState(() {
      _error = null;
      _notice = _resetting ? s.passwordResetCodeRequested(email) : s.emailCodeSentTo(email);
    });
    _emailCodeFocus.requestFocus();
  }

  Future<void> _submit() async {
    if (!_ready) return;
    final s = S.of(context);
    if (!isValidEmail(_email.text)) {
      _showError(s.invalidEmail);
      return;
    }
    if (_needsCode && !isValidEmailCode(_emailCode.text)) {
      _showError(s.invalidEmailCode);
      return;
    }
    if (_needsCode && _password.text != _confirm.text) {
      _showError(s.passwordMismatch);
      return;
    }
    final g = AppScope.of(context);
    final resetting = _resetting;
    final server = g.server;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (resetting) {
        if (!g.connected) throw const ORClientFailure(noServer);
        final email = _address;
        await g.client.resetPassword(email: email, code: _emailCode.text, password: _password.text);
        if (mounted && widget.accountEmail != null) {
          // The reset endpoint revokes all sessions, including this one.
          showOUToast(context, s.passwordResetDone);
          Navigator.of(context).popUntil((route) => route.isFirst);
          g.loggedIn = false;
        } else if (mounted) {
          _email.text = email;
          _switchMode(_LoginMode.signIn, notice: s.passwordResetDone);
        }
      } else {
        try {
          await g.signIn(
            _email.text,
            _password.text,
            register: _register,
            code: _register ? _emailCode.text : null,
          );
        } on TwoFactorChallenge catch (challenge) {
          if (!mounted || g.server != server) return;
          setState(() => _busy = false);
          // The password was right; the account also needs its second factor.
          final result = await showOUDialog<Object>(
            context,
            barrierDismissible: false,
            builder: (_) => TwoFactorSignInDialog(challenge: challenge),
          );
          if (!mounted) return;
          if (result is String) _showError(result);
          if (result != true) return;
          _password.clear();
        }
        if (mounted) widget.onSignedIn!();
      }
    } on ORClientFailure catch (e) {
      if (mounted && g.server == server) {
        _showError(
          resetting ? _describeResetFailure(s, e) : describeFailure(s, e),
          serverRecovery:
              isServerConnectionFailure(e) && !(resetting && e.code == 'http_404'),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _switchMode(_LoginMode mode, {String? notice}) => setState(() {
    _mode = mode;
    _error = null;
    _notice = notice;
    _emailCode.clear();
    _password.clear();
    _confirm.clear();
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final g = AppScope.of(context);
    void changed(String _) => setState(() => _error = null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_resetting && widget.accountEmail == null) ...[
          Text(s.passwordResetTitle, style: t.title),
          const SizedBox(height: ORSpace.sm),
        ],
        if (widget.accountEmail case final email?)
          Text(email, style: t.body)
        else
          ORUnderlineField(
            placeholder: s.enterEmail,
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            onChanged: (v) => setState(() {
              _error = null;
              _notice = null;
              _emailCode.clear();
            }),
            textInputAction: TextInputAction.next,
          ),
        if (_needsCode)
          ORUnderlineField(
            placeholder: s.emailCode,
            controller: _emailCode,
            focusNode: _emailCodeFocus,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(6),
            ],
            onChanged: changed,
            textInputAction: TextInputAction.next,
            trailing: ORPressable(
              onTap: _cooldown == 0 && !_busy ? _requestCode : null,
              semanticLabel: _cooldown > 0 ? s.resendIn(_cooldown) : s.getCode,
              builder: (context, st) => Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: ORSpace.xs,
                  vertical: ORSpace.sm,
                ),
                child: Text(
                  _cooldown > 0 ? s.resendIn(_cooldown) : s.getCode,
                  style: t.label.copyWith(
                    fontWeight: FontWeight.w500,
                    color: _cooldown > 0 || _busy
                        ? c.textTertiary
                        : st.hovered
                        ? c.accent
                        : c.accent.withValues(alpha: 0.92),
                  ),
                ),
              ),
            ),
          ),
        ORUnderlineField(
          key: ValueKey(_mode),
          placeholder: _resetting ? s.passwordResetNewPassword : (_register ? s.newPassword : s.password),
          controller: _password,
          obscure: true,
          onChanged: changed,
          textInputAction: _needsCode
              ? TextInputAction.next
              : TextInputAction.done,
          onSubmitted: _needsCode ? null : (_) => _submit(),
        ),
        if (_needsCode)
          ORUnderlineField(
            placeholder: s.confirmPassword,
            controller: _confirm,
            obscure: true,
            onChanged: changed,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
          ),
        AnimatedSize(
          duration: ORMotion.fast,
          child: _error != null
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: ORSpace.sm + 2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_error!, style: t.caption.copyWith(color: c.danger)),
                      if (_showServerRecovery && !g.serverLocked)
                        ORButton(
                          label: g.connected ? s.reconfigureServer : s.configureServer,
                          variant: ORButtonVariant.ghost,
                          size: ORButtonSize.small,
                          onPressed: () => editServer(context),
                        ),
                    ],
                  ),
                )
              : _notice != null
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: ORSpace.sm + 2),
                  child: Text(
                    _notice!,
                    style: t.caption.copyWith(color: c.textSecondary),
                  ),
                )
              : const SizedBox(width: double.infinity, height: ORSpace.xl),
        ),
        _BigButton(
          label: _resetting ? s.passwordResetSubmit : (_register ? s.createAccount : s.login),
          enabled: _ready,
          busy: _busy,
          onTap: _submit,
        ),
        if (widget.accountEmail == null) ...[
          const SizedBox(height: ORSpace.lg),
          Row(
            children: [
              if (!_resetting)
                Text(
                  _register ? s.haveAccount : s.noAccount,
                  style: t.label.copyWith(color: c.textTertiary),
                ),
              ORPressable(
                onTap: _busy
                    ? null
                    : () => _switchMode(_needsCode ? _LoginMode.signIn : _LoginMode.register),
                semanticLabel: _resetting ? s.passwordResetBack : (_register ? s.goLogin : s.goRegister),
                builder: (context, _) => Text(
                  _resetting ? s.passwordResetBack : (_register ? s.goLogin : s.goRegister),
                  style: t.label.copyWith(color: c.accent),
                ),
              ),
              const Spacer(),
              if (!_needsCode)
                ORPressable(
                  onTap: _busy ? null : () => _switchMode(_LoginMode.reset),
                  semanticLabel: s.forgot,
                  builder: (context, _) => Text(
                    s.forgot,
                    style: t.label.copyWith(color: c.textTertiary),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

String _describeResetFailure(S s, ORClientFailure e) => switch (e.code) {
  _ when s.reason(e.message) != null => s.reason(e.message)!,
  'http_404' => s.passwordResetUnsupported,
  ORClientFailure.invalidResponse => s.passwordResetFailed,
  ORClientFailure.superseded => s.passwordResetFailed,
  _ => describeFailure(s, e),
};

/// Graphic captcha before requesting an email verification code. Pops with
/// the server cooldown in seconds.
class _CaptchaDialog extends StatefulWidget {
  const _CaptchaDialog({required this.email, required this.forReset});
  final String email;
  final bool forReset;

  @override
  State<_CaptchaDialog> createState() => _CaptchaDialogState();
}

class _CaptchaDialogState extends State<_CaptchaDialog> {
  static const _demoCode = '7K4M';

  final _input = TextEditingController();
  CaptchaChallenge? _challenge;
  bool _loading = false;
  bool _submitting = false;
  String? _error;
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      if (AppScope.of(context).connected) {
        unawaited(_load());
      }
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _load({bool keepError = false}) async {
    final g = AppScope.of(context);
    if (!g.connected) {
      setState(() {
        if (!keepError) _error = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      if (!keepError) _error = null;
    });
    try {
      final challenge = await g.client.requestCaptcha();
      if (!mounted) return;
      setState(() => _challenge = challenge);
    } on ORClientFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _challenge = null;
        _error = describeFailure(S.of(context), e);
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  bool get _canSubmit {
    if (_loading || _submitting) return false;
    if (_input.text.trim().length < 4) return false;
    final g = AppScope.of(context);
    return !g.connected || _challenge != null;
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    final s = S.of(context);
    final g = AppScope.of(context);
    final answer = _input.text.trim();
    if (!g.connected) {
      if (answer.toUpperCase() != _demoCode) {
        setState(() {
          _error = s.captchaInvalid;
          _input.clear();
        });
        return;
      }
      Navigator.of(context).pop(60);
      return;
    }
    final challenge = _challenge!;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final sendCode = widget.forReset ? g.client.sendPasswordResetCode : g.client.sendRegisterCode;
      final ticket = await sendCode(
        email: widget.email,
        captchaId: challenge.id,
        captchaCode: answer,
      );
      if (mounted) Navigator.of(context).pop(ticket.cooldown);
    } on ORClientFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _error = widget.forReset ? _describeResetFailure(s, e) : describeFailure(s, e);
        _submitting = false;
        _input.clear();
      });
      // The server consumes the captcha on every attempt; fetch a fresh one.
      unawaited(_load(keepError: true));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final g = AppScope.of(context);
    final challenge = _challenge;

    Widget imageBox;
    if (!g.connected) {
      imageBox = const _DemoCaptchaImage(code: _demoCode);
    } else if (_loading) {
      imageBox = Center(
        child: SizedBox.square(
          dimension: 18,
          child: ORLoading(
            strokeWidth: 2,
            color: c.textTertiary,
          ),
        ),
      );
    } else if (challenge != null) {
      imageBox = Image.memory(
        challenge.image,
        width: 148,
        height: 48,
        fit: BoxFit.fill,
        gaplessPlayback: true,
      );
    } else {
      imageBox = Center(
        child: Text(
          s.captchaRefresh,
          style: t.caption.copyWith(color: c.accent),
        ),
      );
    }

    return ORDialog(
      title: s.captchaTitle,
      width: 380,
      closeTooltip: s.cancel,
      actions: [
        ORButton(
          label: s.cancel,
          variant: ORButtonVariant.secondary,
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
        ),
        ORButton(label: s.captchaSend, onPressed: _canSubmit ? _submit : null),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(s.captchaHint, style: t.label.copyWith(color: c.textSecondary)),
          const SizedBox(height: ORSpace.lg),
          Row(
            children: [
              Tooltip(
                message: s.captchaRefresh,
                child: ORPressable(
                  onTap: _loading || _submitting
                      ? null
                      : () => unawaited(_load()),
                  semanticLabel: s.captchaRefresh,
                  builder: (context, _) => ClipRRect(
                    borderRadius: BorderRadius.circular(ORRadius.md),
                    child: Container(
                      width: 148,
                      height: 48,
                      decoration: BoxDecoration(
                        color: c.surfaceMuted,
                        borderRadius: BorderRadius.circular(ORRadius.md),
                        border: Border.all(color: c.border),
                      ),
                      child: imageBox,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: ORSpace.sm),
              ORIconButton(
                icon: AppIcons.refresh,
                tooltip: s.captchaRefresh,
                iconSize: 20,
                onPressed: _loading || _submitting
                    ? null
                    : () => unawaited(_load()),
              ),
            ],
          ),
          const SizedBox(height: ORSpace.md),
          ORUnderlineField(
            placeholder: s.captchaPlaceholder,
            controller: _input,
            autofocus: true,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z0-9]')),
              LengthLimitingTextInputFormatter(4),
            ],
            onChanged: (_) => setState(() => _error = null),
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null) ...[
            const SizedBox(height: ORSpace.sm),
            Text(_error!, style: t.caption.copyWith(color: c.danger)),
          ],
        ],
      ),
    );
  }
}

/// Static preview captcha shown only in demo mode (no server configured).
class _DemoCaptchaImage extends StatelessWidget {
  const _DemoCaptchaImage({required this.code});
  final String code;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFFEDF2FA),
      alignment: Alignment.center,
      child: Text(
        code,
        style: context.or.text.title.copyWith(
          color: const Color(0xFF1F4FA8),
          letterSpacing: 6,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// Tall rounded button that turns grey (not faded) while disabled.
class _BigButton extends StatelessWidget {
  const _BigButton({
    required this.label,
    required this.enabled,
    required this.onTap,
    this.busy = false,
  });
  final String label;
  final bool enabled;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    final t = context.or.text;
    return ORPressable(
      onTap: enabled ? onTap : null,
      semanticLabel: label,
      builder: (context, st) => AnimatedContainer(
        duration: ORMotion.fast,
        height: 50,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: !enabled
              ? (c.isDark
                    ? Colors.white.withValues(alpha: 0.08)
                    : const Color(0xFFE3E7EE))
              : st.pressed
              ? Color.lerp(c.accent, Colors.black, 0.12)
              : st.hovered
              ? Color.lerp(c.accent, Colors.black, 0.06)
              : c.accent,
          borderRadius: BorderRadius.circular(ORRadius.lg),
        ),
        child: busy
            ? SizedBox.square(
                dimension: 20,
                child: ORLoading(
                  strokeWidth: 2,
                  color: c.textTertiary,
                ),
              )
            : Text(
                label,
                style: t.headline.copyWith(
                  fontWeight: FontWeight.w500,
                  color: enabled ? c.onAccent : c.textTertiary,
                ),
              ),
      ),
    );
  }
}

/// "服务器 relay.example.com 更改" line; tapping opens the address editor.
class ServerLine extends StatelessWidget {
  const ServerLine({super.key, this.center = true});
  final bool center;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final g = AppScope.of(context);
    // Served by the signal server itself: the address is the page's origin.
    if (g.serverLocked) return const SizedBox.shrink();
    return ORPressable(
      onTap: () => editServer(context),
      semanticLabel: s.serverAddress,
      builder: (context, st) => Padding(
        padding: const EdgeInsets.symmetric(vertical: ORSpace.sm),
        child: Row(
          mainAxisSize: center ? MainAxisSize.min : MainAxisSize.max,
          children: [
            Icon(AppIcons.dns, size: 15, color: c.textTertiary),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                '${s.server}  ${serverLabel(s, g)}',
                overflow: TextOverflow.ellipsis,
                style: t.label.copyWith(color: c.textTertiary),
              ),
            ),
            if (isPlainServer(g.server)) ...[
              const SizedBox(width: ORSpace.sm),
              Text(
                s.serverPlainTag,
                style: t.caption.copyWith(color: c.warning),
              ),
            ],
            const SizedBox(width: ORSpace.sm),
            Text(
              g.connected || AppState.demoMode ? s.changeServer : s.configureServer,
              style: t.label.copyWith(
                color: st.hovered ? c.accent : c.accent.withValues(alpha: 0.9),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens the address editor without changing the active server until Save.
Future<void> editServer(BuildContext context) async {
  final state = AppScope.of(context);
  if (state.serverLocked) return;
  await showServerAddressPrompt(
    context,
    initialServer: state.server,
    loggedIn: state.loggedIn,
    onCheck: state.client.checkServer,
    onSave: state.setServer,
  );
}

Future<void> showServerAddressPrompt(
  BuildContext context, {
  required String initialServer,
  required bool loggedIn,
  required Future<void> Function(String address) onCheck,
  required Future<void> Function(String address) onSave,
}) {
  final phone = context.or.metrics.isPhone;
  final editor = _ServerAddressEditor(
    phone: phone,
    initialServer: initialServer,
    loggedIn: loggedIn,
    onCheck: onCheck,
    onSave: onSave,
  );
  if (phone) {
    return Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => editor));
  }
  return showOUDialog<void>(context, builder: (_) => editor);
}

class _ServerAddressEditor extends StatefulWidget {
  const _ServerAddressEditor({
    required this.phone,
    required this.initialServer,
    required this.loggedIn,
    required this.onCheck,
    required this.onSave,
  });

  final bool phone;
  final String initialServer;
  final bool loggedIn;
  final Future<void> Function(String address) onCheck;
  final Future<void> Function(String address) onSave;

  @override
  State<_ServerAddressEditor> createState() => _ServerAddressEditorState();
}

class _ServerAddressEditorState extends State<_ServerAddressEditor> {
  late final _address = TextEditingController(text: widget.initialServer);
  bool _checking = false;
  bool _saving = false;
  bool _reachable = false;
  String? _result;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _clearResult(String _) => setState(() => _result = null);

  Future<void> _check() async {
    final address = _address.text.trim();
    if (_checking || _saving || address.isEmpty) return;
    final s = S.of(context);
    setState(() {
      _checking = true;
      _result = null;
    });
    String message;
    var reachable = false;
    try {
      await widget.onCheck(address);
      message = s.serverReachable;
      reachable = true;
    } on ORClientFailure catch (error) {
      message = switch (error.code) {
        ORClientFailure.invalidServer => s.invalidServer,
        ORClientFailure.network => s.networkError,
        _ => s.serverUnexpectedResponse,
      };
    }
    if (!mounted) return;
    setState(() {
      _checking = false;
      if (_address.text.trim() == address) {
        _reachable = reachable;
        _result = message;
      }
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final s = S.of(context);
    setState(() => _saving = true);
    try {
      await widget.onSave(_address.text);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } on ORClientFailure {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _reachable = false;
        _result = s.invalidServer;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final address = _address.text.trim();
    final form = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(s.serverHint, style: t.label),
        const SizedBox(height: ORSpace.md),
        ORTextField(
          controller: _address,
          placeholder: 'https://relay.example.com',
          prefixIcon: AppIcons.dns,
          onChanged: _clearResult,
          suffix: Padding(
            padding: const EdgeInsets.only(right: ORSpace.xs),
            child: ORButton(
              label: _checking ? s.checkingServer : s.checkServer,
              variant: ORButtonVariant.ghost,
              size: ORButtonSize.small,
              onPressed: _checking || _saving || address.isEmpty ? null : _check,
            ),
          ),
        ),
        if (isPlainServer(address)) ...[
          const SizedBox(height: ORSpace.sm),
          Text(s.serverPlainHint, style: t.caption.copyWith(color: c.warning)),
        ],
        if (AppState.defaultServer.isNotEmpty && address != AppState.defaultServer) ...[
          const SizedBox(height: ORSpace.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: ORButton(
              label: s.useDefaultServer,
              variant: ORButtonVariant.ghost,
              size: ORButtonSize.small,
              onPressed: _saving ? null : () {
                _address.text = AppState.defaultServer;
                _clearResult(_address.text);
              },
            ),
          ),
        ],
        if (_result != null) ...[
          const SizedBox(height: ORSpace.sm),
          Semantics(
            liveRegion: true,
            child: Text(
              _result!,
              style: t.caption.copyWith(color: _reachable ? c.online : c.danger),
            ),
          ),
        ],
        if ((widget.loggedIn && address != widget.initialServer) ||
            (address.isEmpty && widget.initialServer.isNotEmpty)) ...[
          const SizedBox(height: ORSpace.sm),
          Text(address.isEmpty ? s.removeServerHint : s.serverChangeSignsOut, style: t.caption),
        ],
      ],
    );
    if (widget.phone) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: ORTopBar.page(title: Text(s.serverAddress)),
        body: SafeArea(
          top: false,
          child: ListView(
            padding: EdgeInsets.all(context.or.metrics.pagePadding),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              ORListGroup(
                header: s.server,
                children: [Padding(padding: const EdgeInsets.all(ORSpace.lg), child: form)],
              ),
              const SizedBox(height: ORSpace.xl),
              ORButton(label: s.save, onPressed: _saving ? null : _save),
            ],
          ),
        ),
      );
    }
    return ORDialog(
      title: s.serverAddress,
      width: 400,
      closeTooltip: s.cancel,
      actions: [
        ORButton(
          label: s.cancel,
          variant: ORButtonVariant.secondary,
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
        ),
        ORButton(label: s.save, onPressed: _saving ? null : _save),
      ],
      child: form,
    );
  }
}

/// Phone sign-in page: account and password only (no QR — the phone is the
/// device that scans the desktop's code).
class LoginPage extends StatelessWidget {
  const LoginPage({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    final g = AppScope.of(context);
    void done() {
      FocusScope.of(context).unfocus();
      g.loggedIn = true;
      Navigator.of(context).pop();
    }

    return Scaffold(
      backgroundColor: c.background,
      appBar: const ORTopBar.page(),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth >= 600;
            return SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight),
                child: Align(
                  alignment: wide ? Alignment.center : Alignment.topCenter,
                  child: Container(
                    constraints: wide ? const BoxConstraints(maxWidth: 440) : null,
                    decoration: wide
                        ? BoxDecoration(
                            color: c.surface,
                            borderRadius: BorderRadius.circular(ORRadius.xl),
                          )
                        : null,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: ORSpace.xxl),
                        Center(child: ORBrandMark(size: 52, wordmark: S.of(context).appName)),
                        const SizedBox(height: 44),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 36),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const ServerLine(center: false),
                              const SizedBox(height: ORSpace.sm),
                              LoginForm(onSignedIn: done),
                            ],
                          ),
                        ),
                        const SizedBox(height: ORSpace.xxl),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Desktop sign-in window: account and password, plus a folded corner that
/// switches to QR (scanned by the phone app).
class LoginDialog extends StatefulWidget {
  const LoginDialog({super.key, this.qr = false});
  final bool qr;

  @override
  State<LoginDialog> createState() => _LoginDialogState();
}

class _LoginDialogState extends State<LoginDialog> {
  late bool _qr = widget.qr;
  bool _expired = false;
  bool? _usePhoneServer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _usePhoneServer ??= !AppScope.of(context).connected && !AppState.demoMode;
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final g = AppScope.of(context);
    final pairingAvailable = canPairLoginQr && !g.serverLocked;
    final usePairing = pairingAvailable && _usePhoneServer == true;
    void done() {
      g.loggedIn = true;
      Navigator.of(context).pop();
    }

    final body = _qr
        ? Column(
            key: const ValueKey('qr'),
            children: [
              Text(s.qrLogin, style: t.title),
              const SizedBox(height: ORSpace.xl),
              usePairing
                  ? LanQrSignIn(onSignedIn: done)
                  : g.connected
                  ? QrSignIn(onSignedIn: done)
                  : ORPressable(
                      onTap: () => setState(() => _expired = !_expired),
                      builder: (context, _) => ORQrPlaceholder(
                        size: 188,
                        expired: _expired,
                        expiredLabel: s.qrExpired,
                      ),
                    ),
              const SizedBox(height: ORSpace.lg),
              Text(usePairing ? s.qrLanHint : s.scanHint,
                  style: t.label, textAlign: TextAlign.center),
              if (pairingAvailable && g.connected) ...[
                const SizedBox(height: ORSpace.sm),
                ORButton(
                  label: usePairing ? s.qrUseCurrentServer : s.qrUsePhoneServer,
                  variant: ORButtonVariant.ghost,
                  size: ORButtonSize.small,
                  onPressed: () => setState(() => _usePhoneServer = !usePairing),
                ),
              ],
              const SizedBox(height: ORSpace.lg),
              ORButton(
                label: s.accountPasswordLogin,
                variant: ORButtonVariant.ghost,
                size: ORButtonSize.small,
                onPressed: () => setState(() => _qr = false),
              ),
            ],
          )
        : Column(
            key: const ValueKey('form'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: ORBrandMark(size: 40, wordmark: S.of(context).appName),
              ),
              const SizedBox(height: 36),
              LoginForm(onSignedIn: done),
            ],
          );

    return ORDialog(
      width: 420,
      showClose: false,
      scrollBody: false,
      padding: EdgeInsets.zero,
      child: Stack(
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(44, 52, 44, ORSpace.xl),
                  child: AnimatedSwitcher(duration: ORMotion.normal, child: body),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: ORSpace.xl,
                  vertical: ORSpace.xs,
                ),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: c.divider)),
                ),
                child: const ServerLine(center: false),
              ),
            ],
          ),
          Positioned(
            top: 0,
            right: 0,
            child: _CornerToggle(
              icon: _qr ? AppIcons.keyboardAlt : ORIcons.qrCode,
              tooltip: _qr ? s.accountPasswordLogin : s.qrLogin,
              onTap: () => setState(() => _qr = !_qr),
            ),
          ),
        ],
      ),
    );
  }
}

/// Live QR sign-in: asks the server for a code, shows it as a link the phone
/// scans, and polls until the phone approves. Expired codes refresh on tap.
class QrSignIn extends StatefulWidget {
  const QrSignIn({super.key, required this.onSignedIn});
  final VoidCallback onSignedIn;

  @override
  State<QrSignIn> createState() => _QrSignInState();
}

class _QrSignInState extends State<QrSignIn> {
  QrTicket? _ticket;
  bool _expired = false;
  String? _error;
  Timer? _poll;
  bool _claimed = false;
  late final AppState _g = AppScope.of(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ticket == null && _error == null && _poll == null) _start();
  }

  Future<void> _start() async {
    _poll?.cancel();
    setState(() {
      _ticket = null;
      _expired = false;
      _error = null;
    });
    try {
      final device = _g.client.device;
      final ticket = await _g.client.startQr(
        deviceName: device?.name ?? localDeviceName(),
        platform: device?.platform ?? localPlatform(),
      );
      if (!mounted) return;
      setState(() => _ticket = ticket);
      _poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
    } on ORClientFailure catch (e) {
      if (mounted) setState(() => _error = describeFailure(S.of(context), e));
    }
  }

  Future<void> _check() async {
    final ticket = _ticket;
    if (ticket == null || _expired) return;
    if (ticket.expires <= DateTime.now().millisecondsSinceEpoch ~/ 1000) {
      _poll?.cancel();
      setState(() => _expired = true);
      return;
    }
    try {
      final session = await _g.client.claimQr(ticket);
      if (session == null || !mounted) return;
      _claimed = true;
      _poll?.cancel();
      _g.signedIn();
      widget.onSignedIn();
    } on ORClientFailure catch (e) {
      if (!mounted) return;
      if (e.code == ORClientFailure.expired) {
        _poll?.cancel();
        setState(() => _expired = true);
      }
      // Network blips: keep polling.
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    final ticket = _ticket;
    if (ticket != null && !_claimed) unawaited(_g.client.cancelQr(ticket));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final t = context.or.text;
    final c = context.or.colors;
    final ticket = _ticket;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ORPressable(
          onTap: _expired || _error != null ? _start : null,
          semanticLabel: s.refresh,
          builder: (context, _) => ORQrPlaceholder(
            size: 188,
            data: ticket?.link.toString(),
            expired: _expired || _error != null,
            expiredLabel: _error == null ? s.qrExpired : s.refresh,
          ),
        ),
        const SizedBox(height: ORSpace.sm),
        SizedBox(
          height: 20,
          child: _error != null
              ? Text(
                  _error!,
                  style: t.caption.copyWith(color: c.danger),
                  textAlign: TextAlign.center,
                )
              : ticket == null
              ? const SizedBox.shrink()
              : Text(
                  '${s.qrCheck}  ${ticket.check}',
                  style: t.caption.copyWith(letterSpacing: 1),
                ),
        ),
      ],
    );
  }
}

/// Folded top-right corner holding an icon (QR ↔ password).
class _CornerToggle extends StatelessWidget {
  const _CornerToggle({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    return Tooltip(
      message: tooltip,
      child: ORPressable(
        onTap: onTap,
        semanticLabel: tooltip,
        builder: (context, st) => ClipRRect(
          borderRadius: const BorderRadius.only(
            topRight: Radius.circular(ORRadius.xl),
          ),
          child: ClipPath(
            clipper: _CornerClipper(),
            child: AnimatedContainer(
              duration: ORMotion.fast,
              width: 64,
              height: 64,
              color: st.hovered
                  ? c.accent.withValues(alpha: 0.16)
                  : c.accentSoft,
              alignment: const Alignment(0.45, -0.45),
              child: Icon(icon, size: 24, color: c.accent),
            ),
          ),
        ),
      ),
    );
  }
}

class _CornerClipper extends CustomClipper<Path> {
  @override
  Path getClip(Size s) => Path()
    ..moveTo(0, 0)
    ..lineTo(s.width, 0)
    ..lineTo(s.width, s.height)
    ..close();

  @override
  bool shouldReclip(covariant CustomClipper<Path> oldClipper) => false;
}
