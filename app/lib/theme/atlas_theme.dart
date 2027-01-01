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

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'house_style.g.dart';

export 'house_style.g.dart';

/// The house-style values that differ between the dark and the light theme.
/// Spacing, radii and type are the same in both, so they stay constants.
class AtlasTokens extends ThemeExtension<AtlasTokens> {
  const AtlasTokens({
    required this.colors,
    required this.status,
    required this.kind,
  });

  final AppColorRamp colors;

  /// Read run state through `runStatus` in `run_status.dart`: a status hue
  /// means a state, and nothing else in the app may use one.
  final StatusPalette status;

  /// Read the hue of a branch type through `BranchTypeStyle.hue`.
  final NodeKindPalette kind;

  static const AtlasTokens dark = AtlasTokens(
    colors: AppColorRamp.dark,
    status: StatusPalette.dark,
    kind: NodeKindPalette.dark,
  );
  static const AtlasTokens light = AtlasTokens(
    colors: AppColorRamp.light,
    status: StatusPalette.light,
    kind: NodeKindPalette.light,
  );

  static AtlasTokens of(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  @override
  AtlasTokens copyWith({
    AppColorRamp? colors,
    StatusPalette? status,
    NodeKindPalette? kind,
  }) =>
      AtlasTokens(
        colors: colors ?? this.colors,
        status: status ?? this.status,
        kind: kind ?? this.kind,
      );

  @override
  AtlasTokens lerp(ThemeExtension<AtlasTokens>? other, double t) =>
      other is! AtlasTokens
          ? this
          : AtlasTokens(
              colors: AppColorRamp.lerp(colors, other.colors, t),
              status: StatusPalette.lerp(status, other.status, t),
              kind: NodeKindPalette.lerp(kind, other.kind, t),
            );
}

extension AtlasTokensContext on BuildContext {
  /// The active theme's tokens. A widget pumped without [buildAtlasTheme] still
  /// gets the values of the surrounding brightness.
  AtlasTokens get tokens {
    final theme = Theme.of(this);
    return theme.extension<AtlasTokens>() ?? AtlasTokens.of(theme.brightness);
  }
}

/// The height of a button or a field: denser with a pointer than with a finger.
double get controlHeight => switch (defaultTargetPlatform) {
      TargetPlatform.android ||
      TargetPlatform.iOS =>
        AppSpacing.controlHeightPhone,
      _ => AppSpacing.controlHeightDesktop,
    };

/// The Material theme for [brightness], from the house-style tokens alone.
ThemeData buildAtlasTheme(Brightness brightness) {
  final tokens = AtlasTokens.of(brightness);
  final ramp = tokens.colors;
  final text = _textTheme(ramp);
  final focusSide = WidgetStateProperty.resolveWith<BorderSide?>(
    (states) => states.contains(WidgetState.focused)
        ? BorderSide(color: ramp.focusRing, width: AppStroke.focusRing)
        : null,
  );
  // Hover is a pointer hint and not a selection, so it stays neutral. A tint
  // rather than a fill keeps the label of an accent button readable.
  final overlay = WidgetStateProperty.resolveWith<Color?>((states) {
    if (states.contains(WidgetState.pressed)) {
      return ramp.accent.withValues(alpha: AppOpacity.interactiveTint);
    }
    if (states.contains(WidgetState.hovered)) {
      return ramp.textFaint.withValues(alpha: AppOpacity.interactiveTint);
    }
    return states.contains(WidgetState.focused) ? ramp.focusOverlay : null;
  });
  const controlShape =
      RoundedRectangleBorder(borderRadius: _controlRadius);
  OutlineInputBorder inputBorder(Color color, double width) =>
      OutlineInputBorder(
        borderRadius: _controlRadius,
        borderSide: BorderSide(color: color, width: width),
      );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: ColorScheme(
      brightness: brightness,
      primary: ramp.accent,
      onPrimary: ramp.onAccent,
      secondary: ramp.accent,
      onSecondary: ramp.onAccent,
      error: tokens.status.failed,
      onError: ramp.surface,
      surface: ramp.surface,
      onSurface: ramp.text,
      onSurfaceVariant: ramp.textMuted,
      outline: ramp.line,
      outlineVariant: ramp.lineStrong,
      surfaceTint: AppColorRamp.transparent,
    ),
    scaffoldBackgroundColor: ramp.canvas,
    canvasColor: ramp.canvas,
    hoverColor: ramp.raised,
    focusColor: ramp.focusOverlay,
    fontFamily: AppTypeFaces.sans,
    fontFamilyFallback: const [AppTypeFaces.emoji],
    textTheme: text,
    primaryTextTheme: text,
    extensions: [tokens],
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: ramp.focusRing,
      selectionColor: ramp.accent.withValues(alpha: AppOpacity.interactiveTint),
      selectionHandleColor: ramp.focusRing,
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: ramp.raised,
      hintStyle: AppTypeScale.body.copyWith(color: ramp.textFaint),
      contentPadding: const EdgeInsets.all(AppSpacing.sm),
      border: inputBorder(ramp.lineStrong, AppStroke.divider),
      enabledBorder: inputBorder(ramp.lineStrong, AppStroke.divider),
      focusedBorder: inputBorder(ramp.focusRing, AppStroke.focusRing),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: ramp.accent,
        foregroundColor: ramp.onAccent,
        textStyle: AppTypeScale.label,
        minimumSize: Size(0, controlHeight),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: controlShape,
      ).copyWith(overlayColor: overlay, side: focusSide),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: ramp.text,
        textStyle: AppTypeScale.label,
        minimumSize: Size(0, controlHeight),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        side: BorderSide(color: ramp.lineStrong),
        shape: controlShape,
      ).copyWith(
        overlayColor: overlay,
        side: WidgetStateProperty.resolveWith((states) =>
            focusSide.resolve(states) ?? BorderSide(color: ramp.lineStrong)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      // The plain accent is too pale for text on a light surface.
      style: TextButton.styleFrom(foregroundColor: ramp.accentText)
          .copyWith(overlayColor: overlay, side: focusSide),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: ramp.textMuted,
        iconSize: AppIconSize.row,
        minimumSize: Size.square(controlHeight),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: controlShape,
      ).copyWith(overlayColor: overlay, side: focusSide),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected)
                ? ramp.accent.withValues(alpha: AppOpacity.interactiveTint)
                : ramp.card),
        foregroundColor: WidgetStateProperty.all(ramp.text),
        textStyle: WidgetStateProperty.all(AppTypeScale.label),
        minimumSize: WidgetStateProperty.all(Size(0, controlHeight)),
        overlayColor: overlay,
        shape: WidgetStateProperty.all(controlShape),
        side: WidgetStateProperty.resolveWith((states) =>
            focusSide.resolve(states) ?? BorderSide(color: ramp.lineStrong)),
      ),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: AppMotion.tooltipWait,
      showDuration: AppMotion.tooltipShow,
      decoration: BoxDecoration(
        color: ramp.text,
        borderRadius: _controlRadius,
      ),
      textStyle: AppTypeScale.label.copyWith(color: ramp.surface),
    ),
  );
}

const BorderRadius _controlRadius =
    BorderRadius.all(Radius.circular(AppRadius.control));

/// Every slot is set, because Material fills an unset one with Roboto.
TextTheme _textTheme(AppColorRamp ramp) {
  final title = AppTypeScale.narration.copyWith(color: ramp.text);
  final body = AppTypeScale.body.copyWith(color: ramp.text);
  final label = AppTypeScale.label.copyWith(color: ramp.textMuted);
  final section = AppTypeScale.sectionLabel.copyWith(color: ramp.textMuted);
  return TextTheme(
    displayLarge: title,
    displayMedium: title,
    displaySmall: title,
    headlineLarge: title,
    headlineMedium: title,
    headlineSmall: title,
    titleLarge: title,
    titleMedium: body,
    titleSmall: section,
    bodyLarge: body,
    bodyMedium: body,
    bodySmall: label,
    labelLarge: label,
    labelMedium: label,
    labelSmall: section,
  );
}
