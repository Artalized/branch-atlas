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
import 'package:flutter/services.dart';

import 'house_style.g.dart';

/// The licence text of each bundled type face, by family.
const Map<String, String> fontLicenceAssets = {
  AppTypeFaces.sans: 'assets/fonts/IBM-Plex-Sans-OFL.txt',
  AppTypeFaces.mono: 'assets/fonts/JetBrains-Mono-OFL.txt',
  AppTypeFaces.emoji: 'assets/fonts/Noto-Emoji-OFL.txt',
};

/// Adds the licences of the bundled type faces to the app's licence registry.
void registerFontLicences() {
  LicenseRegistry.addLicense(() async* {
    for (final MapEntry(key: family, value: asset)
        in fontLicenceAssets.entries) {
      yield LicenseEntryWithLineBreaks(
        [family],
        await rootBundle.loadString(asset),
      );
    }
  });
}
