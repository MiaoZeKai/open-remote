// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/widgets.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart' show Icons;

/// Bottom tabs use separate Cupertino glyphs for the two states. Keep the
/// code points in sync with the Cupertino font loaded by the UIKit tab bar.
abstract final class ORTabIcons {
  static const IconData devices = CupertinoIcons.tv;
  static const IconData devicesSelected = CupertinoIcons.tv_fill;
  static const IconData assist = CupertinoIcons.person_2;
  static const IconData assistSelected = CupertinoIcons.person_2_fill;
  static const IconData account = CupertinoIcons.person;
  static const IconData accountSelected = CupertinoIcons.person_fill;
}

/// Marks the mobile and desktop Device Center subtrees where thin Material
/// Symbols Rounded icons are retained. Every other surface uses classic 0.1.9
/// icons ([AppIcons] / [ORIcons]).
class ORDeviceCenterIconScope extends InheritedWidget {
  const ORDeviceCenterIconScope({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ORDeviceCenterIconScope>() !=
      null;

  @override
  bool updateShouldNotify(ORDeviceCenterIconScope oldWidget) => false;
}

/// Thin Material Symbols Rounded glyphs used exclusively in the mobile and
/// desktop Device Center.
abstract final class ORDeviceCenterIcons {
  static const IconData devices = Symbols.tv_rounded;
  static const IconData chevronRight = Symbols.chevron_right_rounded;
  static const IconData chevronUp = Symbols.keyboard_arrow_up_rounded;
  static const IconData chevronDown = Symbols.keyboard_arrow_down_rounded;
  static const IconData fileTransfer = Symbols.drive_file_move_rounded;
  static const IconData viewMode = Symbols.smart_display_rounded;
  static const IconData terminal = Symbols.terminal_rounded;
  static const IconData portMapping = Symbols.settings_ethernet_rounded;
  static const IconData power = Symbols.power_settings_new_rounded;
  static const IconData restart = Symbols.restart_alt_rounded;
  static const IconData powerOff = Symbols.power_off_rounded;
  static const IconData gridView = Symbols.grid_view_rounded;
  static const IconData apps = Symbols.apps_rounded;
  static const IconData add = Symbols.add_rounded;
  static const IconData devicesOther = Symbols.devices_other_rounded;
  static const IconData cloudOff = Symbols.cloud_off_rounded;
}

/// Classic 0.1.9 Material Icons used across the app outside the Device Center.
abstract final class AppIcons {
  /// Thin-line stroke weight used by [ORDeviceCenterIcons] (Material Symbols).
  static const double defaultWeight = 200;

  /// Selected/active stroke weight for variable Material Symbols glyphs.
  static const double activeWeight = defaultWeight;

  /// Heavier stroke weight for badge glyphs when using variable fonts.
  static const double badgeWeight = 300;

  /// Default optical size for variable Material Symbols glyphs.
  static const double defaultOpticalSize = 24;

  /// Optical size tuned for an icon rendered at [size] dp so larger variable
  /// glyphs keep the same thin rendered stroke instead of scaling thick.
  static double opticalSizeFor(double size) => size.clamp(20.0, 48.0).toDouble();

  /// Default font variation grade.
  static const double defaultGrade = 0;

  /// Default outline (unfilled) axis value.
  static const double defaultFill = 0;

  /// Filled axis value for selected/active indicators.
  static const double activeFill = 1;

  /// Visual size for desktop toolbar icons.
  static const double toolbarSize = 20;

  /// References one glyph in each Material Symbols font family so Flutter's
  /// release `--tree-shake-icons` strips unused Outlined/Sharp fonts (~18 MB)
  /// down to ~2 KB instead of bundling them whole.
  static void ensureTreeShaking() =>
      MaterialSymbolsBase.forceCompileTimeTreeShaking();

  // ---------------------------------------------------------------------------
  // Navigation, Chrome & Window Controls
  // ---------------------------------------------------------------------------
  static const IconData back = Icons.arrow_back_rounded;
  static const IconData backIos = Icons.arrow_back_ios_new_rounded;
  static const IconData forward = Icons.arrow_forward_rounded;
  static const IconData arrowUp = Icons.arrow_upward_rounded;
  static const IconData arrowDown = Icons.arrow_downward_rounded;
  static const IconData chevronLeft = Icons.chevron_left_rounded;
  static const IconData chevronRight = Icons.chevron_right_rounded;
  static const IconData chevronUp = Icons.keyboard_arrow_up_rounded;
  static const IconData chevronDown = Icons.keyboard_arrow_down_rounded;
  static const IconData unfoldMore = Icons.unfold_more_rounded;
  static const IconData arrowDropUp = Icons.arrow_drop_up;
  static const IconData arrowDropDown = Icons.arrow_drop_down;
  static const IconData doubleArrowRight =
      Icons.keyboard_double_arrow_right_rounded;
  static const IconData doubleArrowDown =
      Icons.keyboard_double_arrow_down_rounded;
  static const IconData menu = Icons.menu_rounded;
  static const IconData more = Icons.more_vert_rounded;
  static const IconData moreHoriz = Icons.more_horiz_rounded;
  static const IconData close = Icons.close_rounded;
  static const IconData fullscreen = Icons.fullscreen_rounded;
  static const IconData fullscreenExit = Icons.fullscreen_exit_rounded;
  static const IconData openInFull = Icons.open_in_full_rounded;
  static const IconData closeFullscreen = Icons.close_fullscreen_rounded;
  static const IconData openInNew = Icons.open_in_new_rounded;
  static const IconData dragHandle = Icons.drag_handle_rounded;
  static const IconData windowMinimize = Icons.remove_rounded;
  static const IconData windowMaximize = Icons.crop_square_rounded;
  static const IconData windowRestore = Icons.filter_none_rounded;
  static const IconData windows = Icons.filter_none_rounded;

  // ---------------------------------------------------------------------------
  // Primary Destinations & Layout
  // ---------------------------------------------------------------------------
  static const IconData devices = Icons.tv_rounded;
  static const IconData devicesSelected = Icons.tv_rounded;
  static const IconData assist = Icons.group_rounded;
  static const IconData assistSelected = Icons.group_rounded;
  static const IconData account = Icons.person_outline_rounded;
  static const IconData accountSelected = Icons.person_rounded;
  static const IconData favorites = Icons.star_outline_rounded;
  static const IconData favoritesSelected = Icons.star_rounded;
  static const IconData gridView = Icons.grid_view_rounded;
  static const IconData apps = Icons.apps_rounded;
  static const IconData spaceDashboard = Icons.space_dashboard_outlined;
  static const IconData viewQuilt = Icons.view_quilt_outlined;

  // ---------------------------------------------------------------------------
  // Device Tools & Common Actions
  // ---------------------------------------------------------------------------
  static const IconData fileTransfer = Icons.drive_file_move_outlined;
  static const IconData viewMode = Icons.smart_display_outlined;
  static const IconData terminal = Icons.terminal_rounded;
  static const IconData portMapping = Icons.settings_ethernet_rounded;
  static const IconData power = Icons.power_settings_new_rounded;
  static const IconData powerOff = Icons.power_off_outlined;
  static const IconData restart = Icons.restart_alt_rounded;
  static const IconData refresh = Icons.refresh_rounded;
  static const IconData add = Icons.add_rounded;
  static const IconData addBox = Icons.add_box_outlined;
  static const IconData addToQueue = Icons.add_to_queue_rounded;
  static const IconData edit = Icons.edit_outlined;
  static const IconData rename = Icons.drive_file_rename_outline_rounded;
  static const IconData delete = Icons.delete_outline_rounded;
  static const IconData removeCircle = Icons.remove_circle_outline_rounded;
  static const IconData search = Icons.search_rounded;
  static const IconData copy = Icons.copy_rounded;
  static const IconData paste = Icons.content_paste_rounded;
  static const IconData download = Icons.download_rounded;
  static const IconData upload = Icons.upload_rounded;
  static const IconData received = Icons.move_to_inbox_rounded;
  static const IconData selectAll = Icons.select_all_rounded;
  static const IconData undo = Icons.undo_rounded;
  static const IconData redo = Icons.redo_rounded;
  static const IconData send = Icons.send_rounded;
  static const IconData play = Icons.play_arrow_rounded;
  static const IconData stop = Icons.stop_circle_outlined;
  static const IconData swapHoriz = Icons.swap_horiz_rounded;
  static const IconData swapVert = Icons.swap_vert_rounded;
  static const IconData route = Icons.alt_route_rounded;
  static const IconData link = Icons.link_rounded;
  static const IconData linkOff = Icons.link_off_rounded;
  static const IconData build = Icons.build_rounded;
  static const IconData rocket = Icons.rocket_launch_rounded;
  static const IconData gift = Icons.card_giftcard_rounded;
  static const IconData campaign = Icons.campaign_rounded;
  static const IconData systemUpdate = Icons.system_update_alt_rounded;
  static const IconData update = Icons.arrow_upward_rounded;

  // ---------------------------------------------------------------------------
  // Status, Indicators & Feedback
  // ---------------------------------------------------------------------------
  static const IconData check = Icons.check_rounded;
  static const IconData checkCircle = Icons.check_circle_outline_rounded;
  static const IconData cancel = Icons.cancel_rounded;
  static const IconData error = Icons.error_outline_rounded;
  static const IconData info = Icons.info_outline_rounded;
  static const IconData help = Icons.help_outline_rounded;
  static const IconData priorityHigh = Icons.priority_high_rounded;
  static const IconData visibility = Icons.visibility_outlined;
  static const IconData visibilityOff = Icons.visibility_off_outlined;
  static const IconData star = Icons.star_outline_rounded;
  static const IconData radioChecked = Icons.radio_button_checked_rounded;
  static const IconData radioUnchecked = Icons.radio_button_off_rounded;
  static const IconData circle = Icons.circle_outlined;
  static const IconData notifications = Icons.notifications_none_rounded;
  static const IconData notificationsOff = Icons.notifications_off_outlined;
  static const IconData markEmailRead = Icons.mark_email_read_outlined;
  static const IconData cloud = Icons.cloud_outlined;
  static const IconData cloudOff = Icons.cloud_off_rounded;

  // ---------------------------------------------------------------------------
  // Security & Account
  // ---------------------------------------------------------------------------
  static const IconData shield = Icons.shield_outlined;
  static const IconData verifiedUser = Icons.verified_user_outlined;
  static const IconData securityWarning = Icons.gpp_maybe_outlined;
  static const IconData addModerator = Icons.add_moderator_outlined;
  static const IconData removeModerator = Icons.remove_moderator_outlined;
  static const IconData lock = Icons.lock_outline_rounded;
  static const IconData lockOpen = Icons.lock_open_outlined;
  static const IconData lockPerson = Icons.lock_person_outlined;
  static const IconData key = Icons.key_rounded;
  static const IconData vpnKey = Icons.vpn_key_outlined;
  static const IconData fingerprint = Icons.fingerprint;
  static const IconData manageAccounts = Icons.manage_accounts_outlined;
  static const IconData accountCircle = Icons.account_circle_outlined;
  static const IconData person = Icons.person_outline_rounded;
  static const IconData logout = Icons.logout_rounded;

  // ---------------------------------------------------------------------------
  // Display, Devices & Network
  // ---------------------------------------------------------------------------
  static const IconData desktop = Icons.desktop_windows_outlined;
  static const IconData computer = Icons.computer_rounded;
  static const IconData laptop = Icons.laptop_mac_rounded;
  static const IconData monitor = Icons.monitor_outlined;
  static const IconData connectedTv = Icons.connected_tv_rounded;
  static const IconData devicesOther = Icons.devices_other_rounded;
  static const IconData screenShare = Icons.screen_share_outlined;
  static const IconData cast = Icons.cast_rounded;
  static const IconData switchVideo = Icons.switch_video_outlined;
  static const IconData fitScreen = Icons.fit_screen_outlined;
  static const IconData pictureInPicture =
      Icons.picture_in_picture_alt_outlined;
  static const IconData screenshot = Icons.screenshot_outlined;
  static const IconData screenRotation = Icons.screen_rotation_rounded;
  static const IconData monitorHeart = Icons.monitor_heart_outlined;
  static const IconData signal = Icons.signal_cellular_alt_rounded;
  static const IconData networkCheck = Icons.network_check_rounded;
  static const IconData publicNetwork = Icons.public_rounded;
  static const IconData language = Icons.language_rounded;
  static const IconData translate = Icons.translate_rounded;
  static const IconData dns = Icons.dns_outlined;
  static const IconData usb = Icons.usb_rounded;
  static const IconData storage = Icons.storage_rounded;
  static const IconData window = Icons.window;

  // ---------------------------------------------------------------------------
  // Input, Audio, Settings & Content
  // ---------------------------------------------------------------------------
  static const IconData keyboard = Icons.keyboard_outlined;
  static const IconData keyboardAlt = Icons.keyboard_alt_outlined;
  static const IconData keyboardHide = Icons.keyboard_hide_outlined;
  static const IconData commandKey = Icons.keyboard_command_key_rounded;
  static const IconData spaceBar = Icons.space_bar_rounded;
  static const IconData dialpad = Icons.dialpad_rounded;
  static const IconData mouse = Icons.mouse_outlined;
  static const IconData touchApp = Icons.touch_app_outlined;
  static const IconData click = Icons.ads_click_rounded;
  static const IconData gamepad = Icons.gamepad_outlined;
  static const IconData esports = Icons.sports_esports_outlined;
  static const IconData volumeUp = Icons.volume_up_outlined;
  static const IconData volumeOff = Icons.volume_off_outlined;
  static const IconData mic = Icons.mic_none_outlined;
  static const IconData micOff = Icons.mic_off_rounded;
  static const IconData settings = Icons.settings_outlined;
  static const IconData tune = Icons.tune_rounded;
  static const IconData palette = Icons.palette_outlined;
  static const IconData brightnessAuto = Icons.brightness_auto_outlined;
  static const IconData lightMode = Icons.light_mode_outlined;
  static const IconData darkMode = Icons.dark_mode_outlined;
  static const IconData contrast = Icons.contrast_rounded;
  static const IconData textFields = Icons.text_fields_rounded;
  static const IconData notes = Icons.notes_rounded;
  static const IconData sms = Icons.sms_outlined;
  static const IconData code = Icons.code_rounded;
  static const IconData history = Icons.history_rounded;

  // ---------------------------------------------------------------------------
  // Files & Media
  // ---------------------------------------------------------------------------
  static const IconData folder = Icons.folder_rounded;
  static const IconData folderOpen = Icons.folder_open_outlined;
  static const IconData createNewFolder = Icons.create_new_folder_outlined;
  static const IconData file = Icons.insert_drive_file_outlined;
  static const IconData image = Icons.image_outlined;
  static const IconData photoLibrary = Icons.photo_library_outlined;
  static const IconData movie = Icons.movie_outlined;
  static const IconData musicNote = Icons.music_note_outlined;
  static const IconData pdf = Icons.picture_as_pdf_outlined;
  static const IconData archive = Icons.inventory_2_outlined;

  // ---------------------------------------------------------------------------
  // Sign-In & QR
  // ---------------------------------------------------------------------------
  static const IconData qrCode = Icons.qr_code_2_rounded;
  static const IconData qrScan = Icons.qr_code_scanner_rounded;
  static const IconData phone = Icons.smartphone_rounded;

  // ---------------------------------------------------------------------------
  // OS Platform Marks (for ORPlatformIcon badge tiles)
  // ---------------------------------------------------------------------------
  static const IconData platformWindows = Icons.window;

  /// Apple brand glyph used exclusively in [ORPlatformIcon] filled tiles.
  static const IconData platformMacos = Icons.apple;
  static const IconData platformAndroid = Icons.android;
  static const IconData platformIos = Icons.phone_iphone;
  static const IconData platformWeb = Icons.language;
  static const IconData platformCloud = Icons.cloud_outlined;
}

/// Semantic icon names matching 0.1.9. Toolbar and sidebar glyphs come from
/// the SF-style Cupertino set: one stroke weight and one optical size, so they
/// line up side by side.
abstract final class ORIcons {
  static const IconData windows = CupertinoIcons.square_on_square;
  static const IconData copy = CupertinoIcons.square_on_square;
  static const IconData notifications = CupertinoIcons.bell;
  // Shared by the sidebar, Flutter tabs and native iOS tabs.
  static const IconData devices = CupertinoIcons.tv;
  static const IconData devicesSelected = CupertinoIcons.tv_fill;
  static const IconData assist = CupertinoIcons.person_2;
  static const IconData assistSelected = CupertinoIcons.person_2_fill;
  static const IconData account = CupertinoIcons.person;
  static const IconData accountSelected = CupertinoIcons.person_fill;
  static const IconData favorites = CupertinoIcons.star;
  static const IconData favoritesSelected = CupertinoIcons.star_fill;
  static const IconData menu = CupertinoIcons.line_horizontal_3;
  static const IconData update = CupertinoIcons.arrow_up;
  static const IconData more = CupertinoIcons.ellipsis_vertical;
  static const IconData info = CupertinoIcons.info_circle;
  static const IconData chevronRight = CupertinoIcons.chevron_right;
  static const IconData refresh = CupertinoIcons.arrow_clockwise;
  static const IconData back = CupertinoIcons.back;

  // Sign-in.
  static const IconData qrCode = CupertinoIcons.qrcode;
  static const IconData phone = CupertinoIcons.device_phone_portrait;
  static const IconData scan = CupertinoIcons.viewfinder;

  // Account page.
  static const IconData received = CupertinoIcons.tray_arrow_down;
  static const IconData help = CupertinoIcons.question_circle;
  static const IconData settings = CupertinoIcons.gear;

  /// Visual size for toolbar icons.
  static const double toolbarSize = AppIcons.toolbarSize;
}
