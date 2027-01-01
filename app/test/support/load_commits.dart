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

import 'package:branch_atlas/data/git_provider.dart';

/// The commits of [branchId], waiting for a provider that loads them on demand.
Future<List<Commit>> loadCommits(GitProvider provider, String branchId) async {
  for (var attempt = 0; attempt < 200; attempt++) {
    final commits = provider.getCommits(branchId);
    if (commits.isNotEmpty) {
      return commits;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  return const [];
}
