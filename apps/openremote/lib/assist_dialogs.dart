// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:material_ui/material_ui.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';

import 'pages/add_favorite.dart';
import 'pages/session/assist_code_prompt.dart';
import 'session_window.dart';
import 'state.dart';
import 'strings.dart';

/// Prompts the user to set (or update) a 6–18 character fixed access password
/// for incoming remote assistance sessions.
Future<bool> showFixedPasswordDialog(BuildContext context, AppState g) {
  final current = g.assistSettings;
  return showFixedPasswordPrompt(
    context,
    hasFixedPassword: current?.hasFixedPassword ?? false,
    onSave: (pw) async {
      final nextMode = current?.verifyMode == AssistSettings.verifyTempOnly
          ? AssistSettings.verifyTempAndFixed
          : null;
      await g.updateAssistSettings(verifyMode: nextMode, fixedPassword: pw);
    },
    onClear: () async {
      final nextMode =
          current?.verifyMode == AssistSettings.verifyTempAndFixed
          ? AssistSettings.verifyTempOnly
          : null;
      await g.updateAssistSettings(verifyMode: nextMode, fixedPassword: '');
    },
  );
}

Future<bool> showFixedPasswordPrompt(
  BuildContext context, {
  required bool hasFixedPassword,
  required Future<void> Function(String password) onSave,
  required Future<void> Function() onClear,
}) async {
  final controller = TextEditingController();
  String? error;
  var busy = false;
  final done = await showOUDialog<bool>(
    context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final s = S.of(context);
        Future<void> save() async {
          final pw = controller.text.trim();
          final len = pw.runes.length;
          if (busy) return;
          if (len < minPasswordLength || len > maxPasswordLength) {
            setState(() => error = s.fixedPasswordInvalid);
            return;
          }
          setState(() {
            busy = true;
            error = null;
          });
          try {
            await onSave(pw);
            if (context.mounted) Navigator.pop(context, true);
          } on ORClientFailure catch (e) {
            if (!context.mounted) return;
            setState(() {
              busy = false;
              error = s.reason(e.message) ?? s.operationFailed;
            });
          }
        }

        Future<void> clear() async {
          if (busy) return;
          setState(() {
            busy = true;
            error = null;
          });
          try {
            await onClear();
            if (context.mounted) Navigator.pop(context, true);
          } on ORClientFailure catch (e) {
            if (!context.mounted) return;
            setState(() {
              busy = false;
              error = s.reason(e.message) ?? s.operationFailed;
            });
          }
        }

        return ORDialog(
          title: s.fixedPasswordSetTitle,
          width: 420,
          closeTooltip: s.cancel,
          actions: [
            if (hasFixedPassword)
              ORButton(
                label: s.clearFixedPassword,
                variant: ORButtonVariant.ghost,
                onPressed: busy ? null : clear,
              ),
            ORButton(
              label: s.cancel,
              variant: ORButtonVariant.secondary,
              onPressed: () => Navigator.pop(context, false),
            ),
            ORButton(label: s.save, onPressed: busy ? null : save),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(s.fixedPasswordHint, style: context.or.text.label),
              const SizedBox(height: ORSpace.md),
              ORTextField(
                controller: controller,
                placeholder: s.fixedPasswordPlaceholder,
                prefixIcon: AppIcons.lock,
                obscure: true,
              ),
              if (error != null) ...[
                const SizedBox(height: ORSpace.sm),
                Text(
                  error!,
                  style: context.or.text.caption.copyWith(
                    color: context.or.colors.danger,
                  ),
                ),
              ],
            ],
          ),
        );
      },
    ),
  );
  controller.dispose();
  return done ?? false;
}

/// Dialog to configure verification mode, temp code refresh frequency, and
/// fixed password for this device.
Future<void> showAssistSettingsDialog(BuildContext context, AppState g) async {
  final initial = g.assistSettings;
  if (initial == null) return;
  var verifyMode = initial.verifyMode;
  var refreshPolicy = initial.refreshPolicy;
  final fixedController = TextEditingController();
  var clearFixed = false;
  var hasFixed = initial.hasFixedPassword;
  String? error;
  var busy = false;

  await showOUDialog<void>(
    context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final s = S.of(context);
        final t = context.or.text;
        final c = context.or.colors;
        Future<void> save() async {
          if (busy) return;
          final pw = fixedController.text.trim();
          if (!clearFixed && pw.isNotEmpty) {
            final len = pw.runes.length;
            if (len < minPasswordLength || len > maxPasswordLength) {
              setState(() => error = s.fixedPasswordInvalid);
              return;
            }
          }
          if (verifyMode == AssistSettings.verifyTempAndFixed &&
              !hasFixed &&
              pw.isEmpty) {
            setState(() => error = s.fixedPasswordInvalid);
            return;
          }
          setState(() {
            busy = true;
            error = null;
          });
          try {
            await g.updateAssistSettings(
              verifyMode: verifyMode,
              refreshPolicy: refreshPolicy,
              fixedPassword: clearFixed ? '' : (pw.isNotEmpty ? pw : null),
            );
            if (context.mounted) Navigator.pop(context);
          } on ORClientFailure catch (e) {
            if (!context.mounted) return;
            setState(() {
              busy = false;
              error = s.reason(e.message) ?? s.operationFailed;
            });
          }
        }

        Widget choiceRow(String title, bool selected, VoidCallback onTap) =>
            ORListRow(
              title: title,
              trailing: Icon(
                selected
                    ? AppIcons.radioChecked
                    : AppIcons.radioUnchecked,
                size: 20,
                color: selected ? c.accent : c.textTertiary,
              ),
              onTap: onTap,
            );

        return ORDialog(
          title: s.assistConfigureTitle,
          scrollBody: false,
          width: 480,
          closeTooltip: s.cancel,
          actions: [
            ORButton(
              label: s.cancel,
              variant: ORButtonVariant.secondary,
              onPressed: () => Navigator.pop(context),
            ),
            ORButton(label: s.save, onPressed: busy ? null : save),
          ],
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ORListGroup(
                  header: s.verifyMethod
                      .replaceAll('：', '')
                      .replaceAll(':', '')
                      .trim(),
                  children: [
                    choiceRow(
                      s.tempCodeOnly,
                      verifyMode == AssistSettings.verifyTempOnly,
                      () => setState(
                        () => verifyMode = AssistSettings.verifyTempOnly,
                      ),
                    ),
                    choiceRow(
                      s.tempAndFixed,
                      verifyMode == AssistSettings.verifyTempAndFixed,
                      () => setState(
                        () => verifyMode = AssistSettings.verifyTempAndFixed,
                      ),
                    ),
                    choiceRow(
                      s.allowNoCode,
                      verifyMode == AssistSettings.verifyAllowNoCode,
                      () => setState(
                        () => verifyMode = AssistSettings.verifyAllowNoCode,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: ORSpace.lg),
                ORListGroup(
                  header: s.refreshPolicyLabel,
                  children: [
                    choiceRow(
                      s.refreshAfter,
                      refreshPolicy == AssistSettings.refreshAfterSession,
                      () => setState(
                        () =>
                            refreshPolicy = AssistSettings.refreshAfterSession,
                      ),
                    ),
                    choiceRow(
                      s.refreshDaily,
                      refreshPolicy == AssistSettings.refreshDaily,
                      () => setState(
                        () => refreshPolicy = AssistSettings.refreshDaily,
                      ),
                    ),
                    choiceRow(
                      s.refreshManual,
                      refreshPolicy == AssistSettings.refreshManual,
                      () => setState(
                        () => refreshPolicy = AssistSettings.refreshManual,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: ORSpace.lg),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        s.accessPassword,
                        style: t.label.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (hasFixed && !clearFixed)
                      ORButton(
                        label: s.clearFixedPassword,
                        variant: ORButtonVariant.ghost,
                        size: ORButtonSize.small,
                        onPressed: () => setState(() {
                          clearFixed = true;
                          hasFixed = false;
                          fixedController.clear();
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: ORSpace.xs),
                ORTextField(
                  controller: fixedController,
                  placeholder: hasFixed && !clearFixed
                      ? '${s.fixedPasswordSet} (${s.fixedPasswordPlaceholder})'
                      : s.fixedPasswordPlaceholder,
                  prefixIcon: AppIcons.lock,
                  obscure: true,
                  onChanged: (_) {
                    if (clearFixed) setState(() => clearFixed = false);
                  },
                ),
                const SizedBox(height: ORSpace.xs),
                Text(s.fixedPasswordHint, style: t.caption),
                if (error != null) ...[
                  const SizedBox(height: ORSpace.sm),
                  Text(error!, style: t.caption.copyWith(color: c.danger)),
                ],
              ],
            ),
          ),
        );
      },
    ),
  );
  fixedController.dispose();
}

/// "添加收藏设备" dialog matching the screenshot's three-field form.
Future<bool> showAddFavoriteDialog(
  BuildContext context, {
  String initialAssistId = '',
  String initialCode = '',
}) async {
  if (context.or.metrics.isPhone) {
    return showPhoneAddFavorite(context, initialAssistId: initialAssistId, initialCode: initialCode);
  }
  final g = AppScope.of(context);
  final idCtrl = TextEditingController(text: initialAssistId);
  final codeCtrl = TextEditingController(text: initialCode);
  final aliasCtrl = TextEditingController();
  String? error;
  var busy = false;

  final done = await showOUDialog<bool>(
    context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final s = S.of(context);
        final c = context.or.colors;
        final t = context.or.text;
        final validId = isValidAssistId(idCtrl.text);

        Future<void> submit() async {
          if (busy || !validId) return;
          setState(() {
            busy = true;
            error = null;
          });
          try {
            await g.addFavorite(
              assistId: idCtrl.text,
              code: codeCtrl.text,
              alias: aliasCtrl.text,
            );
            if (context.mounted) Navigator.pop(context, true);
          } on ORClientFailure catch (e) {
            if (!context.mounted) return;
            setState(() {
              busy = false;
              error = s.reason(e.message) ?? s.operationFailed;
            });
          }
        }

        Widget formRow(
          String label,
          TextEditingController controller,
          String placeholder,
        ) => Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: ORSpace.lg,
            vertical: ORSpace.sm + 2,
          ),
          child: Row(
            children: [
              SizedBox(width: 132, child: Text(label, style: t.body)),
              const SizedBox(width: ORSpace.md),
              Expanded(
                child: ORTextField(
                  controller: controller,
                  placeholder: placeholder,
                  onChanged: (_) => setState(() => error = null),
                ),
              ),
            ],
          ),
        );

        return ORDialog(
          title: s.addFavorite,
          width: 520,
          showClose: false,
          closeTooltip: s.cancel,
          actions: [
            ORButton(
              label: s.cancel,
              variant: ORButtonVariant.secondary,
              onPressed: () => Navigator.pop(context, false),
            ),
            ORButton(
              label: s.add,
              onPressed: (!validId || busy) ? null : submit,
            ),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ORListGroup(
                children: [
                  formRow(s.partnerId, idCtrl, s.enterDeviceId),
                  formRow(s.partnerCodeOptional, codeCtrl, s.enterPartnerCode),
                  formRow(s.favoriteAliasOptional, aliasCtrl, s.enterAlias),
                ],
              ),
              if (error != null) ...[
                const SizedBox(height: ORSpace.md),
                Text(error!, style: t.caption.copyWith(color: c.danger)),
              ],
            ],
          ),
        );
      },
    ),
  );
  idCtrl.dispose();
  codeCtrl.dispose();
  aliasCtrl.dispose();
  return done ?? false;
}

Future<bool> showEditFavoriteDialog(
  BuildContext context,
  FavoriteDevice fav,
) async {
  final g = AppScope.of(context);
  final aliasCtrl = TextEditingController(text: fav.alias);
  final codeCtrl = TextEditingController();
  var clearCode = false;
  var busy = false;
  String? error;

  final done = await showOUDialog<bool>(
    context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final s = S.of(context);
        final c = context.or.colors;
        final t = context.or.text;

        Future<void> save() async {
          if (busy) return;
          setState(() {
            busy = true;
            error = null;
          });
          try {
            await g.updateFavorite(
              fav.assistId,
              alias: aliasCtrl.text,
              code: clearCode
                  ? null
                  : (codeCtrl.text.trim().isNotEmpty
                        ? codeCtrl.text.trim()
                        : null),
              clearCode: clearCode,
            );
            if (context.mounted) Navigator.pop(context, true);
          } on ORClientFailure catch (e) {
            if (!context.mounted) return;
            setState(() {
              busy = false;
              error = s.reason(e.message) ?? s.operationFailed;
            });
          }
        }

        return ORDialog(
          title: s.editFavorite,
          width: 460,
          closeTooltip: s.cancel,
          actions: [
            ORButton(
              label: s.cancel,
              variant: ORButtonVariant.secondary,
              onPressed: () => Navigator.pop(context, false),
            ),
            ORButton(label: s.save, onPressed: busy ? null : save),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${s.partnerId}: ${formatAssistId(fav.assistId)}',
                style: t.label,
              ),
              const SizedBox(height: ORSpace.md),
              Text(s.favoriteAliasOptional, style: t.body),
              const SizedBox(height: ORSpace.xs),
              ORTextField(
                controller: aliasCtrl,
                placeholder: s.enterAlias,
                prefixIcon: AppIcons.edit,
              ),
              const SizedBox(height: ORSpace.lg),
              Row(
                children: [
                  Expanded(child: Text(s.partnerCodeOptional, style: t.body)),
                  if (fav.hasSavedCode && !clearCode)
                    ORButton(
                      label: s.clearSavedCode,
                      variant: ORButtonVariant.ghost,
                      size: ORButtonSize.small,
                      onPressed: () => setState(() {
                        clearCode = true;
                        codeCtrl.clear();
                      }),
                    ),
                ],
              ),
              const SizedBox(height: ORSpace.xs),
              ORTextField(
                controller: codeCtrl,
                placeholder: fav.hasSavedCode && !clearCode
                    ? s.savedCodeHint
                    : s.enterPartnerCode,
                prefixIcon: AppIcons.vpnKey,
                onChanged: (_) {
                  if (clearCode) setState(() => clearCode = false);
                },
              ),
              if (error != null) ...[
                const SizedBox(height: ORSpace.sm),
                Text(error!, style: t.caption.copyWith(color: c.danger)),
              ],
            ],
          ),
        );
      },
    ),
  );
  aliasCtrl.dispose();
  codeCtrl.dispose();
  return done ?? false;
}

Future<bool> showRemoveFavoriteDialog(
  BuildContext context,
  FavoriteDevice fav,
) async {
  final g = AppScope.of(context);
  var busy = false;
  String? error;
  final done = await showOUDialog<bool>(
    context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final s = S.of(context);
        Future<void> remove() async {
          if (busy) return;
          setState(() => busy = true);
          try {
            await g.removeFavorite(fav.assistId);
            if (context.mounted) Navigator.pop(context, true);
          } on ORClientFailure catch (e) {
            if (!context.mounted) return;
            setState(() {
              busy = false;
              error = s.reason(e.message) ?? s.operationFailed;
            });
          }
        }

        return ORDialog(
          title: s.removeFavoriteConfirm,
          width: 400,
          closeTooltip: s.cancel,
          actions: [
            ORButton(
              label: s.cancel,
              variant: ORButtonVariant.secondary,
              onPressed: () => Navigator.pop(context, false),
            ),
            ORButton(
              label: s.remove,
              variant: ORButtonVariant.danger,
              onPressed: busy ? null : remove,
            ),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                fav.displayName,
                style: context.or.text.bodyStrong,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: ORSpace.sm),
              Text(s.removeFavoriteHint, style: context.or.text.label),
              if (error != null) ...[
                const SizedBox(height: ORSpace.sm),
                Text(
                  error!,
                  style: context.or.text.caption.copyWith(
                    color: context.or.colors.danger,
                  ),
                ),
              ],
            ],
          ),
        );
      },
    ),
  );
  return done ?? false;
}

/// Prompts for a partner verification code before connecting to [fav],
/// optionally saving the code back into the favorite entry.
Future<void> showConnectFavoriteDialog(
  BuildContext context,
  FavoriteDevice fav, {
  bool view = false,
}) async {
  final result = await showAssistCodePrompt(
    context,
    deviceName: '${fav.displayName} (${formatAssistId(fav.assistId)})',
    canSave: true,
    save: fav.hasSavedCode,
    allowEmpty: true,
  );
  if (result == null || !context.mounted) return;
  final (code, shouldSave) = result;
  await openAssistSession(
    context,
    assistId: fav.assistId,
    displayName: fav.displayName,
    verifyCode: code.isEmpty ? null : code,
    fromFavorite: true,
    saveFavoriteCode: shouldSave,
    platform: fav.platform.isEmpty ? null : fav.platform,
    view: view,
  );
}
