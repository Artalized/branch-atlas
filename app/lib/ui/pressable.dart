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

import 'package:flutter/material.dart';

import '../theme/atlas_theme.dart';

/// Makes a card-like [child] a control: it takes a tap, Enter and Space, and
/// shows the house-style focus ring under keyboard focus. Hover only
/// strengthens the outline, because the accent belongs to focus and selection.
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.onTap,
    required this.borderRadius,
    this.showsHover = true,
    required this.child,
  });

  /// Null disables the control.
  final VoidCallback? onTap;
  final BorderRadius borderRadius;

  /// Off for a control whose own outline carries a meaning.
  final bool showsHover;
  final Widget child;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    final enabled = widget.onTap != null;
    BoxDecoration? outline;
    if (enabled && _focused) {
      outline = BoxDecoration(
        borderRadius: widget.borderRadius,
        border: Border.all(
          color: colors.focusRing,
          width: AppStroke.focusRing,
          strokeAlign: BorderSide.strokeAlignOutside,
        ),
      );
    } else if (enabled && _hovered && widget.showsHover) {
      outline = BoxDecoration(
        borderRadius: widget.borderRadius,
        border: Border.all(color: colors.textFaint),
      );
    }
    return Semantics(
      button: true,
      enabled: enabled,
      child: FocusableActionDetector(
        enabled: enabled,
        mouseCursor:
            enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) => widget.onTap?.call(),
          ),
        },
        onShowFocusHighlight: (value) => setState(() => _focused = value),
        onShowHoverHighlight: (value) => setState(() => _hovered = value),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Container(foregroundDecoration: outline, child: widget.child),
        ),
      ),
    );
  }
}
