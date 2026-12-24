// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:ui' show ViewFocusEvent, ViewFocusState;
import 'dart:math' show Random;

import 'package:xterm/xterm.dart' as xterm;
import 'package:webview_windows/webview_windows.dart' as win;

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:openremote_native/openremote_native.dart';
import 'package:url_launcher/url_launcher.dart';

import '../file_transfer/files_process.dart';
import '../strings.dart';
import 'session/remote_models.dart';
import 'terminal_sessions.dart';
import 'terminal_workspace.dart';

/// Prefer the user's account label. For generated macOS network names,
/// drop the transliterated owner prefix and keep the readable model and suffix.
String terminalDeviceTitle(String name, {required bool renamed}) {
  if (renamed) return name;
  final host = name.replaceFirst(RegExp(r'\.local$', caseSensitive: false), '');
  final model = RegExp(
    r"(?:de|的|['’]s[- ])(MacBook(?:[- ](?:Air|Pro))?|Mac[- ](?:mini|Studio|Pro)|iMac)([- ][0-9]+)?$",
  ).firstMatch(host);
  return (model == null
      ? host
      : '${model[1]}${model[2] ?? ''}'.replaceAll('-', ' '));
}

class TerminalPage extends StatefulWidget {
  const TerminalPage({
    super.key,
    required this.target,
    required this.deviceName,
    this.desktop = false,
    this.embedded = false,
    this.openWindow,
    this.terminateWindow,
    this.onSessionsChanged,
    this.bindWindow,
    this.sessionId,
    this.sessionName,
    this.history = false,
    this.onDesktop,
    this.webController,
    this.leadingInset = 0,
  });
  final RemoteTarget target;
  final String deviceName;
  final bool desktop;
  final bool embedded;
  final Future<void> Function(TerminalSession, bool)? openWindow;
  final Future<bool> Function(String)? terminateWindow;
  final Future<void> Function()? onSessionsChanged;
  final void Function(Future<Object?> Function(String, Object?)?)? bindWindow;
  final String? sessionId, sessionName;
  final bool history;
  final VoidCallback? onDesktop;
  final WebViewController? webController;
  final double leadingInset;
  @override
  State<TerminalPage> createState() => _TerminalPageState();
}

Future<String> terminalHtml({
  required bool mobile,
  String? windowsNonce,
  bool macNative = false,
  ValueChanged<List<String>>? onFonts,
}) async {
  List<String> fonts = const [];
  try {
    fonts =
        await const MethodChannel('openremote_native')
            .invokeListMethod<String>('terminalFonts') ??
        const [];
  } on MissingPluginException {
    // Widget tests have no native plugin.
  } on PlatformException {
    // The bundled font is available even if the OS font service is unavailable.
  }
  onFonts?.call(fonts);
  final families = jsonEncode(fonts).replaceAll('<', r'\u003c');
  final bridge = windowsNonce != null
      ? """
    window.TerminalBridge={postMessage:raw=>
      window.chrome.webview.postMessage(['$windowsNonce',JSON.parse(raw)])};
    window.addEventListener('load',()=>{
      window['$windowsNonce']=window.receive;
      TerminalBridge.postMessage('["ready"]');
    },{once:true});
  """
      : macNative
      ? 'window.TerminalBridge={postMessage:raw=>window.webkit.messageHandlers.TerminalBridge.postMessage(raw)};'
      : '';
  const base = 'assets/terminal/';
  Future<String> asset(String name) => rootBundle.loadString('$base$name');
  final scripts = await Future.wait(
    [
      'xterm',
      'addon-fit',
      'addon-search',
      'addon-unicode-graphemes',
      'client',
    ].map((n) => asset('$n.js')),
  );
  final font = await rootBundle.load(
    '${base}jetbrains-mono-latin-400-normal.woff2',
  );
  return (await asset('page.html'))
      .replaceFirst('/*XTERM*/', await asset('xterm.css'))
      .replaceFirst(
        'FONT_DATA',
        base64Encode(
          font.buffer.asUint8List(font.offsetInBytes, font.lengthInBytes),
        ),
      )
      .replaceFirst(
        '/*SCRIPTS*/',
        'window.mobile=$mobile;window.terminalFonts=$families;$bridge\n${scripts.join("\n;\n")}\n',
      );
}

class _TerminalPageState extends State<TerminalPage>
    with WidgetsBindingObserver {
  late final _nonce = Platform.isWindows
      ? base64UrlEncode(List.generate(24, (_) => Random.secure().nextInt(256)))
      : null;
  bool get _useMacNative => Platform.isMacOS && widget.webController == null;
  Future<String> _html() => terminalHtml(
    mobile: FilesProcess.mobile,
    windowsNonce: _nonce,
    macNative: _useMacNative,
    onFonts: (fonts) => _sessions.fonts = fonts,
  );
  late final _sessions = TerminalSessions(
    send: (event) => _process?.send(event),
    render: _render,
    retry: _connect,
    openWindow: widget.openWindow,
    terminateWindow: widget.terminateWindow,
    onSessionsChanged: widget.onSessionsChanged,
    sessionId: widget.sessionId,
    history: widget.history,
    waitForScreen: widget.openWindow == null,
  );
  win.WebviewController? _edge;
  StreamSubscription<dynamic>? _messages;
  late Future<void> _loaded;
  WebViewController? _web;
  MethodChannel? _macWeb;
  String? _macHtml;
  int _macViewKey = 0;
  FilesProcess? _process;
  int _epoch = 0;
  bool _dialog = false;
  bool _ready = false;
  bool _connecting = false;
  bool _wasConnected = false;
  bool _closingWindow = false;
  late String? _windowTitle = widget.sessionName;
  Timer? _retry;
  StreamSubscription<void>? _windowClosing;
  bool _windowClosed = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sessions.addListener(_syncWindowTitle);
    widget.bindWindow?.call(_handleWindowCommand);
    if (widget.desktop && !widget.embedded) {
      _windowClosing = OpenRemoteNative.windowClosing.listen(
        (_) => _stopForWindowClose(),
      );
    }
    if (widget.openWindow != null) {
      _ready = true;
      _loaded = _connect();
    } else {
      _loadResources();
    }
  }

  /// macOS desktop_multi_window closes a child NSWindow without disposing its
  /// Flutter engine. Detach and stop the helper process on windowClosing so the
  /// closed console never keeps holding the host session's write lease.
  void _stopForWindowClose() {
    if (_windowClosed) return;
    _windowClosed = true;
    _retry?.cancel();
    _epoch++;
    if (_sessions.online) {
      _process?.send({'kind': 'detach'});
    }
    _process?.stop();
    _process = null;
    _macWeb?.setMethodCallHandler(null);
    _macWeb = null;
  }

  void _syncWindowTitle() {
    if (!widget.desktop || widget.sessionId == null) return;
    final name = _sessions.current?.name;
    if (name != null && name != _windowTitle) {
      _windowTitle = name;
      unawaited(OpenRemoteNative.setWindowTitle(name));
    }
  }

  Future<Object?> _handleWindowCommand(String method, Object? arguments) async {
    if (!mounted) return null;
    if (method == 'terminal.refresh') {
      if (_sessions.online) _sessions.refresh();
      return null;
    }
    if (method == 'terminal.terminate' && arguments is String) {
      return _sessions.terminateActive(arguments);
    }
    if (method == 'terminal.close') {
      _stopForWindowClose();
      return null;
    }
    return null;
  }

  Future<void> _closeConsoleWindow() async {
    if (_closingWindow) return;
    _closingWindow = true;
    _stopForWindowClose();
    try {
      await widget.onSessionsChanged?.call().timeout(
        const Duration(seconds: 2),
      );
    } catch (_) {}
    await OpenRemoteNative.closeWindow();
  }

  void _loadResources() {
    _messages?.cancel().ignore();
    _edge?.dispose().ignore();
    _macWeb?.setMethodCallHandler(null);
    _macWeb = null;
    _macHtml = null;
    _ready = false;
    _sessions.connecting();
    if (Platform.isLinux) {
      _ready = true;
      _loaded = _connect();
      return;
    }
    if (_useMacNative) {
      _macViewKey++;
      _loaded = _prepareMacNative();
      return;
    }
    _loaded = Platform.isWindows
        ? _loadWindows(_edge = win.WebviewController())
        : _load(_web = widget.webController ?? WebViewController());
  }

  Future<void> _prepareMacNative() async {
    final html = await _html();
    if (!mounted) return;
    _macHtml = html;
  }

  void _onMacWebViewCreated(int viewId) {
    final ch = MethodChannel('openremote/terminal_webview_$viewId');
    _macWeb?.setMethodCallHandler(null);
    _macWeb = ch;
    ch.setMethodCallHandler((call) async {
      if (!mounted || _macWeb != ch) return null;
      if (call.method == 'ready') {
        if (!_ready) {
          _ready = true;
          unawaited(_connect());
        }
      } else if (call.method == 'message' && call.arguments is String) {
        final list = jsonDecode(call.arguments as String);
        if (list is List) unawaited(_action(list));
      }
      return null;
    });
    final html = _macHtml;
    if (html != null) {
      unawaited(ch.invokeMethod<void>('loadHtml', html));
    }
  }

  Future<void> _loadWindows(win.WebviewController edge) async {
    await edge.initialize();
    if (!mounted) return;
    await edge.setPopupWindowPolicy(win.WebviewPopupWindowPolicy.deny);
    if (!mounted) return;
    _messages = edge.webMessage.listen((value) {
      if (!mounted ||
          value is! List ||
          value.length != 2 ||
          value.first != _nonce) {
        return;
      }
      final message = value.last;
      if (message is! List || message.isEmpty) return;
      if (message.first == 'ready') {
        if (_ready) return;
        _ready = true;
        unawaited(_connect());
      } else if (_ready) {
        unawaited(_action(message));
      }
    });
    final html = await _html();
    if (mounted) await edge.loadStringContent(html);
  }

  Future<void> _load(WebViewController web) async {
    if (FilesProcess.mobile) {
      await web.setOverScrollMode(WebViewOverScrollMode.never);
    }
    await web.setJavaScriptMode(JavaScriptMode.unrestricted);
    await web.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: (request) =>
            !_ready &&
                (request.url.startsWith('data:') ||
                    request.url == 'about:blank')
            ? NavigationDecision.navigate
            : NavigationDecision.prevent,
        onPageFinished: (_) async {
          if (!_ready && mounted) {
            _ready = true;
            await _connect();
          }
        },
      ),
    );
    await web.addJavaScriptChannel(
      'TerminalBridge',
      onMessageReceived: (message) {
        final list = jsonDecode(message.message);
        if (list is List) unawaited(_action(list));
      },
    );
    if (mounted) await web.loadHtmlString(await _html());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _windowClosing?.cancel().ignore();
    widget.bindWindow?.call(null);
    _sessions.removeListener(_syncWindowTitle);
    WidgetsBinding.instance.removeObserver(this);
    _retry?.cancel();
    _epoch++;
    if (_sessions.online) {
      _process?.send({'kind': 'detach'});
    }
    _process?.stop();
    _process = null;
    _sessions.dispose();
    _web = null;
    _macWeb?.setMethodCallHandler(null);
    _macWeb = null;
    _messages?.cancel().ignore();
    _edge?.dispose().ignore();
    _edge = null;
    super.dispose();
  }

  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    if (event.state == ViewFocusState.focused &&
        widget.desktop &&
        _sessions.ready) {
      _sessions.refresh();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_windowClosed &&
        state == AppLifecycleState.resumed &&
        _wasConnected &&
        _process == null &&
        _ready) {
      unawaited(_connect());
    }
  }

  var _terminal = xterm.Terminal();
  Timer? _poll;
  int _offset = 0;
  bool _replaying = true;
  String? _activeId;
  late ByteConversionSink _output;

  void _linuxRender(Map<String, dynamic> e) {
    final id = e['id'];
    void send(String kind, Map<String, dynamic> data) {
      if (mounted && id == _sessions.active) {
        unawaited(
          _action([
            'send',
            {'id': id, 'kind': kind, ...data},
          ]),
        );
      }
    }

    switch (e['kind']) {
      case 'leave':
      case 'offline':
        _poll?.cancel();
      case 'create':
      case 'attach':
        _poll?.cancel();
        if (id != _activeId || _replaying) {
          _activeId = id;
          _offset = 0;
          _terminal = xterm.Terminal(maxLines: 10000);
          _output = const Utf8Decoder(allowMalformed: true)
              .startChunkedConversion(
                StringConversionSink.from(_SinkForTerminal(_terminal)),
              );
          _terminal.onOutput = (text) {
            if (_replaying || !_sessions.writable) return;
            final data = utf8.encode(text);
            for (var i = 0; i < data.length; i += 12288) {
              send('input', {
                'data': base64Encode(
                  data.sublist(i, (i + 12288).clamp(0, data.length)),
                ),
              });
            }
          };
          _terminal.onResize = (cols, rows, _, _) {
            if (!_replaying) send('resize', {'cols': cols, 'rows': rows});
          };
        }
        _replaying = true;
        send('pull', {
          'offset': _offset,
          'snapshot':
              _offset == 0 && e['history'] != true && e['ended'] != true,
        });
      case 'output':
        if (id != _activeId) return;
        if (e['data'] case final String data) {
          _output.add(base64Decode(data));
        }
        _offset = e['offset'] as int? ?? _offset;
        final caught = _offset >= (e['end'] as int? ?? 0);
        if (_replaying && (caught || e['snapshot'] == true)) {
          _replaying = false;
          _sessions.markScreenReady(id as String);
        }
        if (!caught || e['ended'] != true) {
          final wait = caught && e['follow'] == true;
          _poll = Timer(
            Duration(milliseconds: caught && !wait ? 24 : 0),
            () => send('pull', {'offset': _offset, 'wait': wait}),
          );
        }
      case 'paste':
        if (_sessions.writable) _terminal.paste(e['text'] as String);
    }
  }

  void _render(Map<String, dynamic> event) {
    if (Platform.isLinux) {
      _linuxRender(event);
      return;
    }
    if (!mounted) return;
    if (event['kind'] == 'focus' &&
        event['show'] == true &&
        Platform.isAndroid) {
      unawaited(_focusAndroid());
      return;
    }
    final js = 'window.receive(${jsonEncode(event)})';
    _edge?.executeScript("window['$_nonce']?.(${jsonEncode(event)})").ignore();
    _macWeb?.invokeMethod<void>('eval', js).ignore();
    _web?.runJavaScript(js).ignore();
  }

  static const _window = MethodChannel('openremote/session_window');

  Future<void> _focusAndroid() async {
    final web = _web?.platform;
    final id = _sessions.active;
    if (web is! AndroidWebViewController || id == null || !_sessions.writable) {
      return;
    }
    final focused = await _window.invokeMethod<bool>(
      'focusTerminalView',
      web.webViewIdentifier,
    );
    if (!mounted ||
        focused != true ||
        _sessions.active != id ||
        !_sessions.writable) {
      return;
    }
    await _web?.runJavaScript("window.receive({kind:'focus',show:true})");
  }

  Future<void> _connect() async {
    if (_connecting || _windowClosed || !mounted) return;
    _connecting = true;
    _sessions.connecting();
    _retry?.cancel();
    final epoch = ++_epoch;
    _process?.stop();
    _process = null;
    final target = widget.target;
    void offline() {
      if (epoch != _epoch || !mounted) return;
      _epoch++;
      _process?.stop();
      _process = null;
      _sessions.receive({'kind': 'offline', 'retrying': _wasConnected});
      if (_wasConnected) {
        _wasConnected = false;
        _retry = Timer(const Duration(seconds: 2), _connect);
      }
    }

    try {
      final proc = await FilesProcess.start('terminal-client', target.server);
      if (!mounted || epoch != _epoch) {
        proc.stop();
        return;
      }
      _process = proc;
      proc.events.listen(
        (event) {
          if (epoch != _epoch) return;
          if (event['kind'] == 'connected') {
            _wasConnected = true;
            final route = event['route'];
            if (Platform.isAndroid && (route == 'direct' || route == 'relay')) {
              debugPrintSynchronously('ORTerminalRoute $route');
            }
          }
          _sessions.receive(event);
          if (widget.sessionId != null && _sessions.active == null) {
            unawaited(_closeConsoleWindow());
          }
        },
        onDone: offline,
        onError: (Object _) => offline(),
      );
      proc.send({
        'kind': 'terminal',
        'token': target.token,
        'target': target.target,
        'source': target.source,
        'relayOnly': target.relayOnly,
      });
    } catch (_) {
      _sessions.receive({'kind': 'error', 'error': '无法启动终端组件'});
      offline();
    } finally {
      _connecting = false;
    }
  }

  Future<bool> _confirm(String title, String detail) async =>
      mounted && await terminalConfirm(context, title, detail);

  Future<void> _action(List<dynamic> args) async {
    if (!mounted || args.length != 2 || args[1] is! Map) return;
    final data = Map<String, dynamic>.from(args[1] as Map);
    final action = args[0];
    if (action == 'screenReady') {
      final id = data['id'];
      if (id is String) _sessions.markScreenReady(id);
      return;
    }
    if (action == 'keyboardReady') {
      final web = _web?.platform;
      if (web is AndroidWebViewController &&
          _sessions.writable &&
          data['id'] == _sessions.active) {
        await _window.invokeMethod<void>(
          'showTerminalKeyboard',
          web.webViewIdentifier,
        );
      }
      return;
    }
    if (action == 'send') {
      if (data['id'] != _sessions.active) return;
      if (data['kind'] == 'pull' ||
          (_sessions.writable && {'input', 'resize'}.contains(data['kind']))) {
        _process?.send(data);
      }
      return;
    }
    if (action == 'modifiers') {
      _sessions.receive({'kind': 'modifiers'});
      return;
    }
    if (action == 'find') {
      _sessions.find();
      return;
    }
    if (action == 'create' && widget.webController != null) {
      _sessions.open();
      return;
    }
    final session = _sessions.active;
    if (session == null) return;
    if (_dialog) return;
    _dialog = true;
    final epoch = _epoch;
    try {
      switch (action) {
        case 'copy':
          await Clipboard.setData(ClipboardData(text: data['text'] as String));
        case 'clipboard':
          final value = utf8.decode(base64Decode(data['data'] as String));
          if (await _confirm(S.of(context).termClipboardTitle, value) &&
              epoch == _epoch) {
            await Clipboard.setData(ClipboardData(text: value));
          }
        case 'paste':
          if (!_sessions.writable) return;
          final value = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
          if (value == null || value.isEmpty || value.length > 65536) return;
          if (!mounted) return;
          if (value.contains(RegExp(r'[\r\n\x1b]')) &&
              !await _confirm(S.of(context).termPasteWarning, value)) {
            return;
          }
          if (epoch == _epoch &&
              session == _sessions.active &&
              _sessions.writable) {
            _render({'kind': 'paste', 'text': value});
          }
        case 'link':
          final url = Uri.tryParse(data['url'] as String);
          if (url != null &&
              {'http', 'https'}.contains(url.scheme) &&
              await _confirm(S.of(context).termLinkTitle, url.toString())) {
            await launchUrl(url, mode: LaunchMode.externalApplication);
          }
      }
    } on FormatException {
      _sessions.receive({'kind': 'error', 'error': '终端数据无效'});
    } finally {
      _dialog = false;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _loaded,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        final errorView = OREmptyState(
          icon: AppIcons.error,
          title: Platform.isWindows
              ? S.of(context).termWebViewMissing
              : S.of(context).termLoadFailed,
          action: ORButton(
            label: S.of(context).retry,
            onPressed: () => setState(_loadResources),
          ),
        );
        if (widget.embedded) return errorView;
        return Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                ORTopBar(
                  onBack: widget.desktop
                      ? null
                      : () => Navigator.maybePop(context),
                  backTooltip: S.of(context).termBackToDevice,
                  actions: [
                    if (widget.desktop && ORWindowChrome.captionButtons)
                      const ORWindowCaptionButtons(),
                  ],
                ),
                Expanded(child: errorView),
              ],
            ),
          ),
        );
      }
      return TerminalWorkspace(
        sessions: _sessions,
        deviceName: widget.deviceName,
        desktop: widget.desktop,
        embedded: widget.embedded,
        sessionName: widget.sessionName,
        leadingInset: widget.leadingInset,
        onDesktop: widget.onDesktop,
        paste: () => _action(['paste', {}]),
        screen:
            widget.openWindow != null ||
                snapshot.connectionState != ConnectionState.done
            ? const SizedBox.shrink()
            : Platform.isLinux
            ? xterm.TerminalView(
                _terminal,
                key: ObjectKey(_terminal),
                autofocus: true,
              )
            : _edge != null
            ? win.Webview(
                _edge!,
                permissionRequested: (_, _, _) async =>
                    win.WebviewPermissionDecision.deny,
              )
            : _useMacNative
            ? AppKitView(
                key: ValueKey(_macViewKey),
                viewType: 'openremote/terminal_webview',
                onPlatformViewCreated: _onMacWebViewCreated,
              )
            // No scrollable ancestor competes with the WebView. Leave its
            // recognizers empty so the iOS back edge still belongs to the route.
            : WebViewWidget(controller: _web!),
      );
    },
  );
}

class _SinkForTerminal implements Sink<String> {
  _SinkForTerminal(this.terminal);
  final xterm.Terminal terminal;
  @override
  void add(String data) => terminal.write(data);
  @override
  void close() {}
}
