// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../lan_ui.dart';

import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';

import '../state.dart';
import '../strings.dart';
import 'login.dart' show describeFailure, PasswordChangePage;

/// Opens "账号与安全": a full page on phones, a dialog on larger windows.
Future<void> openAccountSecurity(BuildContext context) {
  if (context.or.metrics.isMobileLayout) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const AccountSecurityPage()),
    );
  }
  final s = S.of(context);
  return showOUDialog<void>(
    context,
    builder: (_) => ORDialog(
      title: s.accountSecurity,
      width: 460,
      closeTooltip: s.done,
      child: const AccountSecurityBody(),
    ),
  );
}

class AccountSecurityPage extends StatelessWidget {
  const AccountSecurityPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    return Scaffold(
      backgroundColor: c.background,
      appBar: ORTopBar.page(title: Text(s.phoneAccountSecurity)),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                ORSpace.lg,
                ORSpace.sm,
                ORSpace.lg,
                ORSpace.xl,
              ),
              children: [
                const AccountSecurityBody(),
                const SizedBox(height: ORSpace.lg),
                ORListGroup(
                  children: [
                    ORListRow(
                      icon: AppIcons.logout,
                      plainIcon: true,
                      title: s.signOut,
                      destructive: true,
                      onTap: () async {
                        final g = AppScope.of(context);
                        if (await confirmAccountExit(context, g) &&
                            context.mounted) {
                          Navigator.of(context).pop();
                          g.loggedIn = false;
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Account row and the two-factor controls.
class AccountSecurityBody extends StatefulWidget {
  const AccountSecurityBody({super.key});

  @override
  State<AccountSecurityBody> createState() => _AccountSecurityBodyState();
}

class _AccountSecurityBodyState extends State<AccountSecurityBody> {
  AccountInfo? _info;
  String? _error, _notice;
  bool _loading = false;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final g = AppScope.of(context);
    if (!g.connected || !g.client.signedIn) return;
    setState(() => _loading = true);
    try {
      final info = await g.client.account();
      if (mounted) setState(() => _info = info);
    } on ORClientFailure catch (e) {
      if (mounted) setState(() => _error = describeFailure(S.of(context), e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _enable() async {
    final s = S.of(context);
    final codes = await showOUDialog<List<String>>(
      context,
      barrierDismissible: false,
      builder: (_) => const _EnableTwoFactorDialog(),
    );
    if (!mounted || codes == null) return;
    await showOUDialog<void>(
      context,
      barrierDismissible: false,
      builder: (_) => RecoveryCodesDialog(codes: codes),
    );
    if (!mounted) return;
    setState(() => _notice = s.twoFactorEnabledNotice);
    await _load();
  }

  Future<void> _disable() async {
    final s = S.of(context);
    final done = await showOUDialog<bool>(
      context,
      builder: (_) => const _CodeDialog(kind: _CodeDialogKind.disable),
    );
    if (!mounted || done != true) return;
    setState(() => _notice = s.twoFactorDisabledNotice);
    await _load();
  }

  Future<void> _regenerate() async {
    final codes = await showOUDialog<List<String>>(
      context,
      builder: (_) => const _CodeDialog(kind: _CodeDialogKind.regenerate),
    );
    if (!mounted || codes == null) return;
    await showOUDialog<void>(
      context,
      barrierDismissible: false,
      builder: (_) => RecoveryCodesDialog(codes: codes),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final g = AppScope.of(context);
    final info = _info;
    final available = g.connected && g.client.signedIn;

    Widget group(List<Widget> rows) => Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(context.or.metrics.cardRadius),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const ORDivider(indent: ORListRow.plainIconIndent),
            rows[i],
          ],
        ],
      ),
    );

    final status = info == null
        ? null
        : Text(
            info.twoFactor ? s.twoFactorOn : s.twoFactorOff,
            style: t.label.copyWith(
              color: info.twoFactor ? c.online : c.textTertiary,
            ),
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        group([
          ORListRow(
            icon: AppIcons.person,
            plainIcon: true,
            title: s.accountEmail,
            trailing: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * .52,
              ),
              child: Text(
                g.userName,
                overflow: TextOverflow.ellipsis,
                style: t.label.copyWith(color: c.textTertiary),
              ),
            ),
          ),
          if (context.or.metrics.isMobileLayout && g.loggedIn)
            ORListRow(
              icon: AppIcons.lock,
              plainIcon: true,
              title: s.changePassword,
              showChevron: true,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => PasswordChangePage(email: g.userName),
                ),
              ),
            ),
        ]),
        const SizedBox(height: ORSpace.lg),
        group([
          ORListRow(
            icon: AppIcons.verifiedUser,
            plainIcon: true,
            title: s.accountTwoFactor,
            subtitle: info != null && info.twoFactor
                ? s.twoFactorRecoveryRemaining(info.recoveryRemaining)
                : null,
            trailing: _loading
                ? SizedBox.square(
                    dimension: 16,
                    child: ORLoading(
                      strokeWidth: 2,
                      color: c.textTertiary,
                    ),
                  )
                : status,
          ),
          if (info != null && !info.twoFactor)
            ORListRow(
              icon: AppIcons.addModerator,
              plainIcon: true,
              title: s.twoFactorEnable,
              showChevron: true,
              onTap: _enable,
            ),
          if (info != null && info.twoFactor) ...[
            ORListRow(
              icon: AppIcons.key,
              plainIcon: true,
              title: s.twoFactorRegenerate,
              showChevron: true,
              onTap: _regenerate,
            ),
            ORListRow(
              icon: AppIcons.removeModerator,
              plainIcon: true,
              title: s.twoFactorDisable,
              destructive: true,
              onTap: _disable,
            ),
          ],
        ]),
        const SizedBox(height: ORSpace.sm),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: ORSpace.lg),
          child: Text(
            available ? s.twoFactorAbout : s.twoFactorNeedsServer,
            style: t.caption.copyWith(color: c.textSecondary),
          ),
        ),
        if (_notice != null) ...[
          const SizedBox(height: ORSpace.md),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: ORSpace.lg),
            child: Text(_notice!, style: t.caption.copyWith(color: c.online)),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: ORSpace.md),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: ORSpace.lg),
            child: Text(_error!, style: t.caption.copyWith(color: c.danger)),
          ),
        ],
        if (info != null && info.admin) ...[
          const SizedBox(height: ORSpace.lg),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: ORSpace.lg),
            child: SelectableText(
              s.adminConsoleHint(
                '${g.server.replaceAll(RegExp(r'/+$'), '')}/admin',
              ),
              style: t.caption.copyWith(color: c.textSecondary),
            ),
          ),
        ],
      ],
    );
  }
}

/// A code input that switches between the 6-digit authenticator code and a
/// recovery code.
class TwoFactorCodeField extends StatelessWidget {
  const TwoFactorCodeField({
    super.key,
    required this.controller,
    required this.recovery,
    this.onChanged,
    this.onSubmitted,
    this.autofocus = true,
  });

  final TextEditingController controller;
  final bool recovery;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return ORUnderlineField(
      key: ValueKey(recovery),
      placeholder: recovery
          ? s.twoFactorRecoveryPlaceholder
          : s.twoFactorCodePlaceholder,
      controller: controller,
      autofocus: autofocus,
      keyboardType: recovery
          ? TextInputType.visiblePassword
          : TextInputType.number,
      inputFormatters: recovery
          ? [
              FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z2-7\- ]')),
              LengthLimitingTextInputFormatter(13),
            ]
          : [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(6),
            ],
      textInputAction: TextInputAction.done,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
    );
  }
}

bool _codeLooksValid(String text, {required bool recovery}) {
  final value = text.trim();
  return recovery
      ? isValidTwoFactorCode(value) && !RegExp(r'^[0-9]{6}$').hasMatch(value)
      : RegExp(r'^[0-9]{6}$').hasMatch(value);
}

class _EnableTwoFactorDialog extends StatefulWidget {
  const _EnableTwoFactorDialog();

  @override
  State<_EnableTwoFactorDialog> createState() => _EnableTwoFactorDialogState();
}

class _EnableTwoFactorDialogState extends State<_EnableTwoFactorDialog> {
  final _code = TextEditingController();
  TwoFactorSetup? _setup;
  String? _error;
  bool _busy = false, _copied = false;
  bool _started = false;
  Timer? _copiedTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      unawaited(_begin());
    }
  }

  @override
  void dispose() {
    _code.dispose();
    _copiedTimer?.cancel();
    super.dispose();
  }

  Future<void> _begin() async {
    final g = AppScope.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final setup = await g.client.setupTwoFactor();
      if (mounted) setState(() => _setup = setup);
    } on ORClientFailure catch (e) {
      if (mounted) setState(() => _error = describeFailure(S.of(context), e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirm() async {
    final s = S.of(context);
    if (!_codeLooksValid(_code.text, recovery: false)) {
      setState(() => _error = s.twoFactorInvalidCode);
      return;
    }
    final g = AppScope.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final codes = await g.enableTwoFactor(_code.text);
      if (mounted) Navigator.of(context).pop(codes);
    } on ORClientFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _error = describeFailure(s, e);
        _code.clear();
      });
      // An expired setup needs a new secret.
      if (e.code == ORClientFailure.expired) unawaited(_begin());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copySecret(String secret) async {
    await Clipboard.setData(ClipboardData(text: secret));
    _copiedTimer?.cancel();
    if (!mounted) return;
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final setup = _setup;
    final phone = context.or.metrics.isPhone;
    return ORDialog(
      title: s.twoFactorEnable,
      width: 420,
      closeTooltip: s.cancel,
      actions: [
        ORButton(
          label: s.cancel,
          variant: ORButtonVariant.secondary,
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
        ),
        ORButton(
          label: s.twoFactorConfirm,
          onPressed: _busy || setup == null ? null : _confirm,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            s.twoFactorScan,
            style: t.label.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: ORSpace.md),
          Center(
            child: setup == null
                ? ORQrPlaceholder(size: phone ? 168 : 184)
                : ORQrPlaceholder(size: phone ? 168 : 184, data: setup.uri),
          ),
          const SizedBox(height: ORSpace.md),
          Text(
            s.twoFactorManual,
            style: t.caption.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: ORSpace.xs),
          Row(
            children: [
              Expanded(
                child: SelectableText(
                  setup?.groupedSecret ?? '—',
                  style: t.mono.copyWith(fontSize: 14, letterSpacing: 1),
                ),
              ),
              if (setup != null)
                ORButton(
                  label: _copied ? s.copied : s.copyKey,
                  size: ORButtonSize.small,
                  variant: ORButtonVariant.ghost,
                  onPressed: () => _copySecret(setup.secret),
                ),
            ],
          ),
          const SizedBox(height: ORSpace.lg),
          Text(
            s.twoFactorEnterCode,
            style: t.label.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: ORSpace.sm),
          TwoFactorCodeField(
            controller: _code,
            recovery: false,
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _confirm(),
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

enum _CodeDialogKind { disable, regenerate }

/// Asks for a code (and, to turn 2FA off, the password). Pops `true` after
/// disabling, or the new recovery codes after regenerating.
class _CodeDialog extends StatefulWidget {
  const _CodeDialog({required this.kind});
  final _CodeDialogKind kind;

  @override
  State<_CodeDialog> createState() => _CodeDialogState();
}

class _CodeDialogState extends State<_CodeDialog> {
  final _password = TextEditingController();
  final _code = TextEditingController();
  bool _recovery = false, _busy = false;
  String? _error;

  bool get _disable => widget.kind == _CodeDialogKind.disable;

  @override
  void dispose() {
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final s = S.of(context);
    if (_disable && _password.text.isEmpty) return;
    if (!_codeLooksValid(_code.text, recovery: _recovery)) {
      setState(() => _error = s.twoFactorInvalidCode);
      return;
    }
    final client = AppScope.of(context).client;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_disable) {
        await client.disableTwoFactor(_password.text, _code.text);
        if (mounted) Navigator.of(context).pop(true);
      } else {
        final codes = await client.regenerateRecoveryCodes(_code.text);
        if (mounted) Navigator.of(context).pop(codes);
      }
    } on ORClientFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _error = describeFailure(s, e);
        _code.clear();
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    return ORDialog(
      title: _disable ? s.twoFactorDisable : s.twoFactorRegenerate,
      width: 400,
      closeTooltip: s.cancel,
      actions: [
        ORButton(
          label: s.cancel,
          variant: ORButtonVariant.secondary,
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
        ),
        ORButton(
          label: _disable ? s.twoFactorDisable : s.verify,
          variant: _disable ? ORButtonVariant.danger : ORButtonVariant.primary,
          onPressed: _busy ? null : _submit,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _disable ? s.twoFactorDisableHint : s.twoFactorRegenerateHint,
            style: t.label.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: ORSpace.lg),
          if (_disable) ...[
            ORUnderlineField(
              placeholder: s.password,
              controller: _password,
              obscure: true,
              autofocus: true,
              textInputAction: TextInputAction.next,
              onChanged: (_) => setState(() => _error = null),
            ),
            const SizedBox(height: ORSpace.md),
          ],
          TwoFactorCodeField(
            controller: _code,
            recovery: _recovery,
            autofocus: !_disable,
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _submit(),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _recovery = !_recovery;
                      _code.clear();
                      _error = null;
                    }),
              child: Text(
                _recovery ? s.twoFactorUseCode : s.twoFactorUseRecovery,
                style: t.caption.copyWith(color: c.accent),
              ),
            ),
          ),
          if (_error != null)
            Text(_error!, style: t.caption.copyWith(color: c.danger)),
        ],
      ),
    );
  }
}

/// Shows recovery codes once, with copy-all.
class RecoveryCodesDialog extends StatefulWidget {
  const RecoveryCodesDialog({super.key, required this.codes});
  final List<String> codes;

  @override
  State<RecoveryCodesDialog> createState() => _RecoveryCodesDialogState();
}

class _RecoveryCodesDialogState extends State<RecoveryCodesDialog> {
  bool _copied = false;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    return ORDialog(
      title: s.twoFactorRecoveryTitle,
      width: 400,
      showClose: false,
      closeTooltip: s.done,
      actions: [
        ORButton(
          label: _copied ? s.copied : s.copyAll,
          variant: ORButtonVariant.secondary,
          onPressed: () async {
            await Clipboard.setData(
              ClipboardData(text: widget.codes.join('\n')),
            );
            if (mounted) setState(() => _copied = true);
          },
        ),
        ORButton(
          label: s.twoFactorSaved,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            s.twoFactorRecoveryHint,
            style: t.label.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: ORSpace.lg),
          Container(
            padding: const EdgeInsets.all(ORSpace.md),
            decoration: BoxDecoration(
              color: c.surfaceMuted,
              borderRadius: BorderRadius.circular(ORRadius.md),
              border: Border.all(color: c.border),
            ),
            child: Wrap(
              spacing: ORSpace.xl,
              runSpacing: ORSpace.sm,
              children: [
                for (final code in widget.codes)
                  SizedBox(
                    width: 120,
                    child: SelectableText(
                      code,
                      style: t.mono.copyWith(fontSize: 14),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Asks for the second factor during a password sign-in. Pops `true` once
/// signed in; a timed-out or locked sign-in pops `false` with the error
/// shown by the caller.
class TwoFactorSignInDialog extends StatefulWidget {
  const TwoFactorSignInDialog({super.key, required this.challenge});
  final TwoFactorChallenge challenge;

  @override
  State<TwoFactorSignInDialog> createState() => _TwoFactorSignInDialogState();
}

class _TwoFactorSignInDialogState extends State<TwoFactorSignInDialog> {
  final _code = TextEditingController();
  bool _recovery = false, _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final s = S.of(context);
    if (!_codeLooksValid(_code.text, recovery: _recovery)) {
      setState(() => _error = s.twoFactorInvalidCode);
      return;
    }
    final g = AppScope.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await g.completeTwoFactor(widget.challenge, _code.text);
      if (mounted) Navigator.of(context).pop(true);
    } on ORClientFailure catch (e) {
      if (!mounted) return;
      final expired =
          widget.challenge.expires <=
          DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (e.code == 'http_423' ||
          expired ||
          (e.message?.contains('超时') ?? false)) {
        Navigator.of(context).pop(s.reason(e.message) ?? s.twoFactorExpired);
        return;
      }
      setState(() {
        _error = describeFailure(s, e);
        _code.clear();
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    return ORDialog(
      title: s.twoFactorSignInTitle,
      width: 380,
      closeTooltip: s.cancel,
      actions: [
        ORButton(
          label: s.cancel,
          variant: ORButtonVariant.secondary,
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
        ),
        ORButton(label: s.verify, onPressed: _busy ? null : _submit),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _recovery
                ? s.twoFactorSignInRecoveryHint
                : s.twoFactorSignInHint(widget.challenge.user),
            style: t.label.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: ORSpace.lg),
          TwoFactorCodeField(
            controller: _code,
            recovery: _recovery,
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _submit(),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _recovery = !_recovery;
                      _code.clear();
                      _error = null;
                    }),
              child: Text(
                _recovery ? s.twoFactorUseCode : s.twoFactorUseRecovery,
                style: t.caption.copyWith(color: c.accent),
              ),
            ),
          ),
          if (_error != null)
            Text(_error!, style: t.caption.copyWith(color: c.danger)),
        ],
      ),
    );
  }
}
