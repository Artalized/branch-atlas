// Copyright 2026 Dennis Logghe
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// GENERATED from house-style/tokens.json, version 0.1.0, by tool/house_style.py.
// Do not edit: see doc/house-style.md.

import 'package:flutter/material.dart';

/// The surface, text and accent ramp for one brightness.
class AppColorRamp {
  const AppColorRamp({
    required this.chrome,
    required this.canvas,
    required this.surface,
    required this.card,
    required this.raised,
    required this.line,
    required this.lineStrong,
    required this.text,
    required this.textMuted,
    required this.textFaint,
    required this.accent,
    required this.accentText,
    required this.onAccent,
    required this.skeleton,
    required this.skeletonHighlight,
    required this.hoverOverlay,
    required this.focusOverlay,
    required this.focusRing,
  });

  /// No colour at all, the same in every theme.
  static const Color transparent = Color(0x00000000);

  /// Outermost chrome (app bar, navigation rail, status bar).
  final Color chrome;

  /// Page background, one step lighter than [chrome].
  final Color canvas;

  /// Default content surface.
  final Color surface;

  /// Card and tile background.
  final Color card;

  /// A surface tier raised above [card] (menus, popovers, hover states).
  final Color raised;

  /// Hairline dividers and default borders.
  final Color line;

  /// Emphasised dividers and borders.
  final Color lineStrong;

  /// Primary body text. Clears WCAG AA (4.5:1) against [card].
  final Color text;

  /// Secondary and label text. Clears WCAG AA (4.5:1) against [card].
  final Color textMuted;

  /// De-emphasised text (placeholders, disabled captions). Clears WCAG AA
  /// (4.5:1) against every surface in the ramp.
  final Color textFaint;

  /// Brand accent, for fills and icons only (selection, active tab indicators,
  /// primary buttons). Not legible as text on every surface: use [accentText]
  /// for that.
  final Color accent;

  /// Brand accent tuned for text (links, active labels). Clears WCAG AA (4.5:1)
  /// against [card] and [raised].
  final Color accentText;

  /// Text and icon colour on an [accent] fill. Near-black in both themes,
  /// because the accent is a warm sand in both.
  final Color onAccent;

  /// Base block colour of skeleton loading placeholders: a muted stand-in for
  /// content, not a new hue.
  final Color skeleton;

  /// The shimmer sweep's brighter endpoint, a subtle step up from [skeleton].
  final Color skeletonHighlight;

  /// The fill behind a hovered clickable row or button: [accent] at low
  /// opacity, a momentary hint rather than a selection.
  final Color hoverOverlay;

  /// The fill behind a keyboard-focused row or button. Stronger than
  /// [hoverOverlay], because focus has no pointer to also signal it.
  final Color focusOverlay;

  /// The keyboard-focus outline. Opaque, so it stays visible against any
  /// surface in the ramp.
  final Color focusRing;

  static const AppColorRamp dark = AppColorRamp(
    chrome: Color(0xFF0B0D11),
    canvas: Color(0xFF0E1014),
    surface: Color(0xFF111418),
    card: Color(0xFF161A20),
    raised: Color(0xFF1A1E25),
    line: Color(0xFF1E222B),
    lineStrong: Color(0xFF2A2F3A),
    text: Color(0xFFE7E9EE),
    textMuted: Color(0xFFA3ABB8),
    textFaint: Color(0xFF7F889A),
    accent: Color(0xFFDBCB9F),
    accentText: Color(0xFFDBCB9F),
    onAccent: Color(0xFF0E1014),
    skeleton: Color(0xFF1A1E25),
    skeletonHighlight: Color(0xFF2A2F3A),
    hoverOverlay: Color(0x1FDBCB9F),
    focusOverlay: Color(0x33DBCB9F),
    focusRing: Color(0xFFDBCB9F),
  );

  static const AppColorRamp light = AppColorRamp(
    chrome: Color(0xFFF6F7F9),
    canvas: Color(0xFFF6F7F9),
    surface: Color(0xFFFFFFFF),
    card: Color(0xFFFFFFFF),
    raised: Color(0xFFF2F3F6),
    line: Color(0xFFE2E5EA),
    lineStrong: Color(0xFFC9CED8),
    text: Color(0xFF14171C),
    textMuted: Color(0xFF4D5563),
    textFaint: Color(0xFF646E82),
    accent: Color(0xFFDBCB9F),
    accentText: Color(0xFF6B5A22),
    onAccent: Color(0xFF14171C),
    skeleton: Color(0xFFF2F3F6),
    skeletonHighlight: Color(0xFFE2E5EA),
    hoverOverlay: Color(0x14DBCB9F),
    focusOverlay: Color(0x29DBCB9F),
    focusRing: Color(0xFF6B5A22),
  );

  /// Interpolates every colour.
  static AppColorRamp lerp(AppColorRamp a, AppColorRamp b, double t) =>
      AppColorRamp(
        chrome: Color.lerp(a.chrome, b.chrome, t)!,
        canvas: Color.lerp(a.canvas, b.canvas, t)!,
        surface: Color.lerp(a.surface, b.surface, t)!,
        card: Color.lerp(a.card, b.card, t)!,
        raised: Color.lerp(a.raised, b.raised, t)!,
        line: Color.lerp(a.line, b.line, t)!,
        lineStrong: Color.lerp(a.lineStrong, b.lineStrong, t)!,
        text: Color.lerp(a.text, b.text, t)!,
        textMuted: Color.lerp(a.textMuted, b.textMuted, t)!,
        textFaint: Color.lerp(a.textFaint, b.textFaint, t)!,
        accent: Color.lerp(a.accent, b.accent, t)!,
        accentText: Color.lerp(a.accentText, b.accentText, t)!,
        onAccent: Color.lerp(a.onAccent, b.onAccent, t)!,
        skeleton: Color.lerp(a.skeleton, b.skeleton, t)!,
        skeletonHighlight: Color.lerp(a.skeletonHighlight, b.skeletonHighlight, t)!,
        hoverOverlay: Color.lerp(a.hoverOverlay, b.hoverOverlay, t)!,
        focusOverlay: Color.lerp(a.focusOverlay, b.focusOverlay, t)!,
        focusRing: Color.lerp(a.focusRing, b.focusRing, t)!,
      );
}

/// The run-state palette: the one colour each state renders in.
class StatusPalette {
  const StatusPalette({
    required this.running,
    required this.succeeded,
    required this.failed,
    required this.waitingForHuman,
    required this.skipped,
    required this.pendingBorder,
    required this.cancelled,
    required this.paused,
    required this.recovering,
    required this.runningText,
    required this.succeededText,
    required this.failedText,
    required this.waitingText,
    required this.recoveringText,
  });

  final Color running;

  final Color succeeded;

  final Color failed;

  final Color waitingForHuman;

  final Color skipped;

  /// Border of the hollow pending render. The fill is fully transparent.
  final Color pendingBorder;

  final Color cancelled;

  final Color paused;

  /// A failed node the Agent Watchdog is recovering.
  final Color recovering;

  /// Text tint for a running status word on this ramp's surfaces.
  final Color runningText;

  final Color succeededText;

  final Color failedText;

  final Color waitingText;

  final Color recoveringText;

  static const StatusPalette dark = StatusPalette(
    running: Color(0xFF58A6FF),
    succeeded: Color(0xFF3FB950),
    failed: Color(0xFFF85149),
    waitingForHuman: Color(0xFFD29922),
    skipped: Color(0xFF6E7681),
    pendingBorder: Color(0xFF2A2F3A),
    cancelled: Color(0xFF484F58),
    paused: Color(0xFFD29922),
    recovering: Color(0xFFDB6D28),
    runningText: Color(0xFF8CC4FF),
    succeededText: Color(0xFF6FD88A),
    failedText: Color(0xFFFF8F88),
    waitingText: Color(0xFFE8B955),
    recoveringText: Color(0xFFF0883E),
  );

  static const StatusPalette light = StatusPalette(
    running: Color(0xFF0969DA),
    succeeded: Color(0xFF1A7F37),
    failed: Color(0xFFCF222E),
    waitingForHuman: Color(0xFF9A6700),
    skipped: Color(0xFF6E7681),
    pendingBorder: Color(0xFFC9CED8),
    cancelled: Color(0xFF57606A),
    paused: Color(0xFF9A6700),
    recovering: Color(0xFFBC4C00),
    runningText: Color(0xFF0861C9),
    succeededText: Color(0xFF177231),
    failedText: Color(0xFFBE1F2A),
    waitingText: Color(0xFF845B00),
    recoveringText: Color(0xFFA84300),
  );

  /// Interpolates every colour.
  static StatusPalette lerp(StatusPalette a, StatusPalette b, double t) =>
      StatusPalette(
        running: Color.lerp(a.running, b.running, t)!,
        succeeded: Color.lerp(a.succeeded, b.succeeded, t)!,
        failed: Color.lerp(a.failed, b.failed, t)!,
        waitingForHuman: Color.lerp(a.waitingForHuman, b.waitingForHuman, t)!,
        skipped: Color.lerp(a.skipped, b.skipped, t)!,
        pendingBorder: Color.lerp(a.pendingBorder, b.pendingBorder, t)!,
        cancelled: Color.lerp(a.cancelled, b.cancelled, t)!,
        paused: Color.lerp(a.paused, b.paused, t)!,
        recovering: Color.lerp(a.recovering, b.recovering, t)!,
        runningText: Color.lerp(a.runningText, b.runningText, t)!,
        succeededText: Color.lerp(a.succeededText, b.succeededText, t)!,
        failedText: Color.lerp(a.failedText, b.failedText, t)!,
        waitingText: Color.lerp(a.waitingText, b.waitingText, t)!,
        recoveringText: Color.lerp(a.recoveringText, b.recoveringText, t)!,
      );
}

/// One identity hue per node kind, drawn as the node outline, the icon chip and
/// the kind label. Every hue clears 3:1 on the card as a non-text colour and
/// 4.5:1 as label text.
class NodeKindPalette {
  const NodeKindPalette({
    required this.agent,
    required this.script,
    required this.pipeline,
    required this.hitl,
    required this.review,
    required this.start,
    required this.watch,
    required this.logic,
    required this.fanOut,
    required this.merge,
  });

  final Color agent;

  final Color script;

  final Color pipeline;

  final Color hitl;

  final Color review;

  final Color start;

  final Color watch;

  final Color logic;

  final Color fanOut;

  final Color merge;

  static const NodeKindPalette dark = NodeKindPalette(
    agent: Color(0xFF2EC4B6),
    script: Color(0xFF9AA7FF),
    pipeline: Color(0xFFC9A2F0),
    hitl: Color(0xFFF07FB4),
    review: Color(0xFFE7A0E0),
    start: Color(0xFFB8C96A),
    watch: Color(0xFFE0A37A),
    logic: Color(0xFFD8C58E),
    fanOut: Color(0xFFA6B8C8),
    merge: Color(0xFFC4AE9C),
  );

  static const NodeKindPalette light = NodeKindPalette(
    agent: Color(0xFF0F7F76),
    script: Color(0xFF4B57C4),
    pipeline: Color(0xFF7B4BB0),
    hitl: Color(0xFFB23A78),
    review: Color(0xFF9A3E93),
    start: Color(0xFF5F7020),
    watch: Color(0xFF9A5426),
    logic: Color(0xFF7A6726),
    fanOut: Color(0xFF4A6278),
    merge: Color(0xFF6E5646),
  );

  /// Interpolates every colour.
  static NodeKindPalette lerp(NodeKindPalette a, NodeKindPalette b, double t) =>
      NodeKindPalette(
        agent: Color.lerp(a.agent, b.agent, t)!,
        script: Color.lerp(a.script, b.script, t)!,
        pipeline: Color.lerp(a.pipeline, b.pipeline, t)!,
        hitl: Color.lerp(a.hitl, b.hitl, t)!,
        review: Color.lerp(a.review, b.review, t)!,
        start: Color.lerp(a.start, b.start, t)!,
        watch: Color.lerp(a.watch, b.watch, t)!,
        logic: Color.lerp(a.logic, b.logic, t)!,
        fanOut: Color.lerp(a.fanOut, b.fanOut, t)!,
        merge: Color.lerp(a.merge, b.merge, t)!,
      );
}

/// Spacing scale and named density constants, in logical pixels.
class AppSpacing {
  const AppSpacing._();

  /// Hairline inset, the smallest step of the scale.
  static const double xxs = 2;

  static const double xs = 4;

  static const double sm = 8;

  static const double md = 12;

  static const double lg = 16;

  static const double xl = 24;

  static const double xxl = 32;

  /// How far a canvas pan may carry the viewport past the graph's edge. Shared
  /// by the editor canvas and the run monitor canvas (REQ-UI-126).
  static const double canvasPanMargin = 32;

  /// Distance of the command palette from the top of the window.
  static const double commandPaletteTopInset = 96;

  /// The workbench rail's width, minimum and maximum alike (REQ-UI-130).
  static const double railWidth = 64;

  static const double sidebarWidth = 256;

  static const double tabBarHeight = 36;

  static const double toolbarHeight = 40;

  static const double listRowHeightDesktop = 28;

  static const double listRowHeightPhone = 52;

  static const double controlHeightDesktop = 28;

  static const double controlHeightPhone = 44;

  static const double statusBarHeight = 26;

  /// Maximum width of the launch panel docked beside the pipelines table
  /// (REQ-UI-086).
  static const double launchPanelMaxWidth = 560;

  /// Below this viewport width the launch panel is a full-width sheet
  /// (REQ-UI-086).
  static const double compactBreakpoint = 720;
}

/// Window widths the layout classes change at, in logical pixels.
class AppBreakpointWidths {
  const AppBreakpointWidths._();

  /// Below this width the layout is compact.
  static const double compactMax = 600;

  /// At and above this width the layout is expanded.
  static const double expandedMin = 1024;
}

/// Material 3 elevation levels. The style prefers flat surface tiers over drop
/// shadows.
class AppElevation {
  const AppElevation._();

  static const double flat = 0;

  static const double raised = 1;

  static const double overlay = 3;

  static const double dialog = 6;
}

/// Outline and divider widths, in logical pixels.
class AppStroke {
  const AppStroke._();

  static const double divider = 1;

  /// The keyboard-focus outline, and the active tab's underline.
  static const double focusRing = 2;

  static const double focusRingOffset = 2;

  /// The outline that carries a node's kind hue.
  static const double nodeOutline = 2;
}

/// Opacities at which one token is tinted over another.
class AppOpacity {
  const AppOpacity._();

  /// The accent tint of a pressed or selected control, and the raised tint of a
  /// hovered button.
  static const double interactiveTint = 0.24;

  /// A status colour tinted over the card, for a status container.
  static const double statusTint = 0.16;

  /// The accent in the track of a switch that is on.
  static const double switchTrack = 0.5;
}

/// Icon sizes, in logical pixels.
class AppIconSize {
  const AppIconSize._();

  /// Rows, tabs and badges.
  static const double row = 16;

  /// The rail and node headers.
  static const double rail = 20;

  /// Empty states only.
  static const double emptyState = 24;
}

/// Corner-radius scale, in logical pixels, plus [BorderRadius] conveniences.
class AppRadius {
  const AppRadius._();

  static const double badge = 4;

  static const double control = 6;

  static const double card = 8;

  static const double phoneCard = 12;
}

/// Durations, in milliseconds. All motion is off under reduced motion.
class AppMotion {
  const AppMotion._();

  /// Hover and pressed, ease-out.
  static const Duration hover = Duration(milliseconds: 120);

  /// Panels, tab switches and scrolling to a target, ease-out.
  static const Duration panel = Duration(milliseconds: 200);

  /// One sweep of the skeleton shimmer.
  static const Duration shimmer = Duration(milliseconds: 1200);

  /// Hover time before a tooltip shows, so it reads as a deliberate disclosure
  /// rather than a flash.
  static const Duration tooltipWait = Duration(milliseconds: 500);

  /// How long a long-pressed tooltip stays after release.
  static const Duration tooltipShow = Duration(milliseconds: 1500);

  static const Duration tooltipExit = Duration(milliseconds: 100);
}

/// The type faces. The faces ship under their own licence, not under the
/// licence of the tokens.
class AppTypeFaces {
  const AppTypeFaces._();

  static const String sans = 'IBM Plex Sans';

  static const String mono = 'JetBrains Mono';

  /// The fallback of every style, so an emoji in agent output never renders as
  /// an empty box.
  static const String emoji = 'Noto Emoji';
}

/// The type scale. Colour is not set here: [label] renders in the muted text
/// colour, and [sectionLabel] is uppercased where it is used.
class AppTypeScale {
  const AppTypeScale._();

  /// Streaming narration text.
  static const TextStyle narration = TextStyle(
    fontFamily: AppTypeFaces.sans,
    fontFamilyFallback: [AppTypeFaces.emoji],
    fontWeight: FontWeight.w600,
    fontSize: 14,
  );

  /// Body text: rows and inspector values. The app's base size.
  static const TextStyle body = TextStyle(
    fontFamily: AppTypeFaces.sans,
    fontFamilyFallback: [AppTypeFaces.emoji],
    fontWeight: FontWeight.w400,
    fontSize: 13,
  );

  /// Tabs, buttons and breadcrumbs. Rendered in the muted text colour.
  static const TextStyle label = TextStyle(
    fontFamily: AppTypeFaces.sans,
    fontFamilyFallback: [AppTypeFaces.emoji],
    fontWeight: FontWeight.w400,
    fontSize: 12,
  );

  /// Section labels, tracked. Uppercased where it is used.
  static const TextStyle sectionLabel = TextStyle(
    fontFamily: AppTypeFaces.sans,
    fontFamilyFallback: [AppTypeFaces.emoji],
    fontWeight: FontWeight.w600,
    fontSize: 10.5,
    letterSpacing: 0.8,
  );

  /// Identifiers and paths.
  static const TextStyle identifier = TextStyle(
    fontFamily: AppTypeFaces.mono,
    fontFamilyFallback: [AppTypeFaces.emoji],
    fontSize: 11.5,
  );

  /// Badges, metadata and timestamps.
  static const TextStyle caption = TextStyle(
    fontFamily: AppTypeFaces.sans,
    fontFamilyFallback: [AppTypeFaces.emoji],
    fontWeight: FontWeight.w400,
    fontSize: 11,
  );

  /// Multi-line code blocks. [identifier] stays for inline identifiers.
  static const TextStyle code = TextStyle(
    fontFamily: AppTypeFaces.mono,
    fontFamilyFallback: [AppTypeFaces.emoji],
    fontWeight: FontWeight.w400,
    fontSize: 12,
    height: 1.5,
  );
}

/// One canonical Material icon per concept, by its name in Flutter's [Icons].
class AppIcons {
  const AppIcons._();

  static const IconData pipeline = Icons.account_tree_outlined;

  static const IconData failed = Icons.cancel;

  static const IconData thread = Icons.chat_bubble_outline;

  static const IconData succeeded = Icons.check_circle;

  static const IconData pending = Icons.circle_outlined;

  static const IconData script = Icons.code;

  static const IconData reply = Icons.reply_outlined;

  static const IconData save = Icons.save_outlined;

  static const IconData settings = Icons.settings_outlined;

  static const IconData hidden = Icons.visibility_off_outlined;

  static const IconData warning = Icons.warning_amber_outlined;
}

/// The glyph of each run state that has none in [AppIcons]. Status glyphs are
/// filled, the exception to outlined by default.
class AppStatusIcons {
  const AppStatusIcons._();

  static const IconData running = Icons.play_circle_filled;

  static const IconData waitingForHuman = Icons.front_hand;

  static const IconData paused = Icons.pause_circle_filled;

  static const IconData cancelled = Icons.block;

  static const IconData skipped = Icons.do_not_disturb_on;

  static const IconData incomplete = Icons.rule;

  static const IconData recovering = Icons.healing;
}
