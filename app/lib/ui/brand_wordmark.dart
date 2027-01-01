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

/// The Artalized wordmark: the name in the mono face, with the A and the I as
/// capitals in rounded squares. The proportions, in em, are those of the brand
/// widget in the Artalized client.
class BrandWordmark extends StatelessWidget {
  const BrandWordmark({super.key, this.size = 16});

  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = context.tokens.colors;
    final letters = AppTypeScale.identifier.copyWith(
      fontSize: size,
      letterSpacing: size * 0.02,
      color: colors.text,
      height: 1,
    );
    Widget boxed(String letter, {required bool outlined}) => Container(
          width: size * 1.12,
          height: size * 1.12,
          margin: EdgeInsets.symmetric(horizontal: size * 0.06),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: outlined ? colors.onAccent : colors.accent,
            border: outlined
                ? Border.all(color: colors.accent, width: size * 0.08)
                : null,
            borderRadius: BorderRadius.circular(size * 0.14),
          ),
          child: Text(
            letter,
            style: letters.copyWith(
              fontWeight: FontWeight.w600,
              color: outlined ? colors.accent : colors.onAccent,
            ),
          ),
        );
    return Semantics(
      label: 'Artalized',
      excludeSemantics: true,
      child: MediaQuery.withNoTextScaling(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('art', style: letters),
            boxed('A', outlined: false),
            Text('l', style: letters),
            boxed('I', outlined: true),
            Text('zed', style: letters),
          ],
        ),
      ),
    );
  }
}
