// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

part of 'strings.dart';

extension TerminalStrings on S {
  String get termDeleteHistoryTitle => _t('删除历史记录？', 'Delete this history?');
  String get termCloseTitle => _t('关闭会话？', 'Close this session?');
  String get termDeleteHistory => _t('删除历史', 'Delete history');
  String get termClose => _t('关闭会话', 'Close session');
  String get termActions => _t('终端操作', 'Terminal actions');
  String get termCopySelection => _t('复制选区', 'Copy selection');
  String get termPaste => _t('粘贴', 'Paste');
  String get termFind => _t('查找', 'Find');
  String get termAppearance => _t('终端外观', 'Terminal appearance');
  String get termRename => _t('重命名', 'Rename');
  String get termViewHistory => _t('只读查看历史', 'View history read-only');
  String get termTheme => _t('配色', 'Colours');
  String get termThemeNight => _t('深色', 'Dark');
  String get termThemeLight => _t('浅色', 'Light');
  String get termThemeBlack => _t('纯黑', 'Black');
  String get termCursor => _t('光标', 'Cursor');
  String get termCursorBlock => _t('方块', 'Block');
  String get termCursorBar => _t('竖线', 'Bar');
  String get termCursorUnderline => _t('底线', 'Underline');
  String get termFontSize => _t('字号', 'Font size');
  String get termFont => _t('字体', 'Font');
  String get termFontSystem => _t('系统等宽', 'System monospace');
  String get termLigatures => _t('连字', 'Ligatures');
  String get termConfirm => _t('确认', 'Confirm');
  String get termDisconnected => _t('连接已断开', 'Disconnected');
  String get termConnected => _t('已连接', 'Connected');
  String get termOffline => _t('已断开', 'Disconnected');
  String get termConnecting => _t('连接中…', 'Connecting…');
  String get termReconnectingShort => _t('重新连接中…', 'Reconnecting…');
  String get termReconnecting =>
      _t('正在重新连接终端…', 'Reconnecting to the terminal…');
  String get termOpening => _t('正在连接终端…', 'Connecting to the terminal…');
  String get termLaunching => _t('正在打开终端…', 'Opening the terminal…');
  String get termLoadingHistory => _t('正在加载终端历史…', 'Loading terminal history…');
  String get termSessions => _t('会话列表', 'Sessions');
  String get termCreate => _t('创建会话', 'New session');
  String get termNew => _t('新建终端', 'New terminal');
  String get termEmpty => _t('暂无终端会话', 'No terminal sessions');
  String get termRemote => _t('远程终端', 'Remote terminal');
  String get termBackToDevice => _t('返回设备', 'Back to device');
  String get termBackToSessions => _t('返回会话列表', 'Back to sessions');
  String get termFailed => _t('终端连接失败', 'Terminal connection failed');
  String get termShowBar => _t('展开快捷栏', 'Show shortcut bar');
  String get termHideBar => _t('收起快捷栏', 'Hide shortcut bar');
  String get termToDesktop => _t('切换到远程桌面', 'Switch to remote desktop');
  String get termTakeRequest =>
      _t('其他设备请求接管输入', 'Another device wants to take over input');
  String get termAllow => _t('同意', 'Allow');
  String get termEndedHistory =>
      _t('会话已结束 · 只读历史', 'Session ended · Read-only history');
  String get termReadOnly =>
      _t('当前只读，其他设备正在输入', 'Read-only. Another device is typing');
  String get termTake => _t('申请接管', 'Request control');
  String get termOutput => _t('终端输出', 'Terminal output');
  String get termMultilineWarning =>
      _t('发送多行文字可能执行多条命令', 'Sending several lines may run several commands');
  String get termRenameTitle => _t('重命名会话', 'Rename session');
  String get termRenameHint => _t('输入新的会话名称', 'Enter a new session name');
  String get termName => _t('会话名称', 'Session name');
  String get termNameLimit => _t('最多 40 个字符', 'Up to 40 characters');
  String get termFindHint => _t('查找输出', 'Find in output');
  String get termPrevious => _t('上一个', 'Previous');
  String get termNext => _t('下一个', 'Next');
  String get termCloseFind => _t('关闭查找', 'Close find');
  String get termInputSettings => _t('输入设置', 'Input settings');
  String get termReturnKey => _t('编辑时按回车', 'Return key while editing');
  String get termSend => _t('发送', 'Send');
  String get termNewline => _t('换行', 'New line');
  String get termSubmit => _t('发送并换行', 'Send and return');
  String get termSendHint =>
      _t('将文字送入终端，不追加回车。', 'Sends the text to the terminal without a return.');
  String get termNewlineHint => _t(
    '在草稿中换行，点发送按钮再送入终端。',
    'Adds a line to the draft. Use the send button to send it.',
  );
  String get termSubmitHint => _t(
    '发送后再向终端按一次回车，可能立即执行命令。',
    'Sends the text and presses Return, which may run the command at once.',
  );
  String get termShortcuts => _t('自定义快捷键', 'Custom shortcuts');
  String get termShortcutsHint => _t(
    '按选择顺序排列。点按已选按键可移除，再次选择可移到末尾。',
    'Keys appear in the order you pick them. Tap a selected key to remove it, or pick it again to move it to the end.',
  );
  String get termReset => _t('恢复默认', 'Restore defaults');
  String get termPhrases => _t('快捷短语', 'Snippets');
  String get termCancelEdit => _t('取消编辑', 'Cancel editing');
  String get termSendText => _t('发送文字', 'Send text');
  String get termExpandKeys => _t('展开快捷键', 'Show shortcuts');
  String get termCompose => _t('编辑输入', 'Edit input');
  String get termHideKeyboard => _t('隐藏键盘', 'Hide keyboard');
  String get termShowKeyboard => _t('显示键盘', 'Show keyboard');
  String get termCollapseKeys => _t('收起快捷键', 'Hide shortcuts');
  String get termClipboardTitle =>
      _t('允许远端写入剪贴板？', 'Let the remote side write to the clipboard?');
  String get termPasteWarning =>
      _t('粘贴可能执行多条命令', 'Pasting may run several commands');
  String get termLinkTitle => _t('打开外部链接？', 'Open this external link?');
  String get termWebViewMissing => _t(
    '终端加载失败，请检查 Microsoft Edge WebView2 运行时',
    'The terminal could not load. Check the Microsoft Edge WebView2 runtime',
  );
  String get termLoadFailed => _t('无法加载终端资源', 'The terminal could not load');
  String termDeleteHistoryHint(String name) => _t(
    '“$name”的记录将永久删除。',
    'The history of "$name" will be deleted for good.',
  );
  String termCloseHint(String name) => _t(
    '“$name”中运行的命令将停止，历史记录保留 7 天。',
    'Commands running in "$name" will stop. Its history is kept for 7 days.',
  );
  String termMore(String name) => _t('$name的更多操作', 'More actions for $name');
  String get termEndedPrefix => _t('已结束 · 只读 · ', 'Ended · Read-only · ');
  String termArrow(String key) => switch (key) {
    '↑' => _t('向上', 'Up'),
    '↓' => _t('向下', 'Down'),
    '←' => _t('向左', 'Left'),
    _ => _t('向右', 'Right'),
  };
}
