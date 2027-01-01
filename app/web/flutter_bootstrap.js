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

{{flutter_js}}
{{flutter_build_config}}

// Flutter fetches a font from Google for a character that no bundled font has.
// The app makes no network font request, so the lookup stays on its own origin,
// where nothing answers it, and such a character shows as an empty box.
_flutter.loader.load({
  config: { fontFallbackBaseUrl: "assets/no-font-fallback/" },
});
