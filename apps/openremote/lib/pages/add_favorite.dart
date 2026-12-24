// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';

import '../state.dart';
import '../strings.dart';

Future<bool> showPhoneAddFavorite(
  BuildContext context, {
  required String initialAssistId,
  required String initialCode,
}) async {
  final saved = await showModalBottomSheet<bool>(
    constraints: const BoxConstraints(maxWidth: 540),
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: false,
    backgroundColor: Colors.transparent,
    builder: (sheet) => Material(
      key: const ValueKey('add-favorite-surface'),
      color: sheet.or.colors.surface,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(ORRadius.md),
      ),
      child: _AddFavoriteSheet(
        id: normalizeAssistId(initialAssistId),
        code: initialCode,
      ),
    ),
  );
  if (saved == true && context.mounted) {
    showOUToast(context, S.of(context).favoriteAdded);
  }
  return saved ?? false;
}

class _AddFavoriteSheet extends StatefulWidget {
  const _AddFavoriteSheet({required this.id, required this.code});
  final String id;
  final String code;

  @override
  State<_AddFavoriteSheet> createState() => _AddFavoriteSheetState();
}

class _AddFavoriteSheetState extends State<_AddFavoriteSheet> {
  late final _id = TextEditingController(text: widget.id);
  late final _code = TextEditingController(text: widget.code);
  final _alias = TextEditingController();
  final _scroll = ScrollController();
  bool _saving = false;
  bool _reveal = false;
  String? _error;

  @override
  void dispose() {
    _scroll.dispose();
    _id.dispose();
    _code.dispose();
    _alias.dispose();
    super.dispose();
  }

  bool get _ready => !_saving && isValidAssistId(_id.text);

  Future<void> _save() async {
    if (!_ready) return;
    FocusScope.of(context).unfocus();
    final s = S.of(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await AppScope.of(context).addFavorite(
        assistId: _id.text,
        code: _code.text.trim(),
        alias: _alias.text.trim(),
      );
      if (mounted && ModalRoute.of(context)!.isCurrent) {
        Navigator.pop(context, true);
      }
    } on ORClientFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = s.reason(e.message) ?? s.operationFailed;
      });
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
  }

  void _changed(TextEditingController field) {
    setState(() {
      _error = null;
      // A prefilled verification code belongs only to the original partner.
      if (field == _id) {
        _code.clear();
        _reveal = false;
      }
    });
  }

  Widget _field(String label, String hint, TextEditingController controller) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final id = controller == _id;
    final password = controller == _code;
    final last = controller == _alias;
    final caption = t.label.copyWith(
      fontSize: 13,
      height: 18 / 13,
      color: c.textSecondary,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: ORSpace.xs),
          child: Text(label, style: caption),
        ),
        const SizedBox(height: ORSpace.md),
        TextField(
          controller: controller,
          enabled: !_saving,
          keyboardType: id ? TextInputType.number : TextInputType.text,
          obscureText: password && !_reveal,
          enableSuggestions: !password,
          autocorrect: false,
          textInputAction: last ? TextInputAction.done : TextInputAction.next,
          inputFormatters: [
            if (id) FilteringTextInputFormatter.digitsOnly,
            if (id || last)
              LengthLimitingTextInputFormatter(
                id ? 9 : 40,
                maxLengthEnforcement: MaxLengthEnforcement.enforced,
              ),
          ],
          onChanged: (_) => _changed(controller),
          onSubmitted: last ? (_) => _save() : null,
          style: t.body.copyWith(fontSize: 15, height: 20 / 15),
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: c.surfaceMuted,
            hintText: hint,
            hintStyle: t.body.copyWith(fontSize: 15, color: c.textTertiary),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: ORSpace.sm,
              vertical: ORSpace.md,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(ORRadius.md),
              borderSide: BorderSide.none,
            ),
            suffixIconConstraints: const BoxConstraints.tightFor(
              width: 44,
              height: 44,
            ),
            suffixIcon: controller.text.isEmpty
                ? null
                : password
                ? IconButton(
                    tooltip: _reveal ? s.hideCode : s.showCode,
                    icon: Icon(
                      _reveal
                          ? AppIcons.visibilityOff
                          : AppIcons.visibility,
                      size: 18,
                    ),
                    onPressed: () => setState(() => _reveal = !_reveal),
                  )
                : IconButton(
                    tooltip: s.clearInput,
                    icon: Icon(
                      AppIcons.close,
                      size: 18,
                      color: c.textTertiary,
                    ),
                    onPressed: () {
                      controller.clear();
                      _changed(controller);
                    },
                  ),
          ),
        ),
        if (id && _error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              ORSpace.xs,
              ORSpace.sm,
              ORSpace.xs,
              ORSpace.xs,
            ),
            child: Semantics(
              liveRegion: true,
              child: Text(_error!, style: caption.copyWith(color: c.danger)),
            ),
          ),
        if (last)
          Padding(
            padding: const EdgeInsets.fromLTRB(ORSpace.xs, 6, ORSpace.xs, 0),
            child: Text(
              '${_alias.text.characters.length}/40',
              textAlign: TextAlign.end,
              style: caption,
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 56,
              child: NavigationToolbar(
                centerMiddle: true,
                middle: Text(
                  s.addFavorite,
                  style: t.body.copyWith(fontSize: 16),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Padding(
                  padding:
                      ORGlassBarButton.actionsPadding(context) ??
                      EdgeInsets.zero,
                  child: ORGlassBarButton.text(
                    s.cancel,
                    _saving ? null : () => Navigator.pop(context),
                  ),
                ),
              ),
            ),
            Divider(height: 1, thickness: .5, color: c.divider),
            Flexible(
              child: SingleChildScrollView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(
                  ORSpace.inset,
                  ORSpace.md,
                  ORSpace.inset,
                  0,
                ),
                child: Column(
                  children: [
                    _field(s.partnerId, s.enterDeviceId, _id),
                    const SizedBox(height: ORSpace.xl),
                    _field(s.partnerCodeOptional, s.enterPartnerCode, _code),
                    const SizedBox(height: ORSpace.xl),
                    _field(s.favoriteAliasOptional, s.enterAlias, _alias),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                ORSpace.inset,
                ORSpace.lg + 2,
                ORSpace.inset,
                ORSpace.lg,
              ),
              child: SizedBox(
                height: 44,
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: c.accent,
                    foregroundColor: c.onAccent,
                    disabledBackgroundColor: c.surfaceMuted,
                    disabledForegroundColor: c.textTertiary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(ORRadius.md),
                    ),
                    textStyle: t.body.copyWith(fontSize: 16),
                  ),
                  onPressed: _ready ? _save : null,
                  child: _saving ? const ORLoading(size: 20) : Text(s.add),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
