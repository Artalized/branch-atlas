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

/// Declarative topology + merge-strategy config, ported from the prototype's
/// `atlas.config.js`. It describes the SHAPE of the repository (branch types,
/// how a parent is derived, which merge strategy each type uses when
/// integrating upward) — never live state. Live ahead/behind counts come from
/// the [GitProvider] at runtime.
class BranchType {
  const BranchType({
    required this.id,
    required this.label,
    required this.match,
    required this.upstream,
    required this.strategy,
  });

  final String id;
  final String label;
  final RegExp match;

  /// Either a fixed parent branch name (`String`), a declarative rule object
  /// served by the pack (`Map`), or a function that derives the parent from
  /// `(name, branchNames)`; `null` means this type is a root.
  ///
  /// The rule object is carried, never interpreted here: on the WebSocket
  /// transport the parent arrives already resolved on the branch record, and
  /// re-deriving it in the client is exactly the drift this type table exists
  /// to prevent.
  final Object? upstream;

  /// Merge strategy used when integrating this type upward.
  final String? strategy;

  /// Never-matching pattern used for a served entry whose `match` the client
  /// cannot compile. Python `re` and Dart `RegExp` are different dialects, so a
  /// pattern the pack derives topology with may still be unparseable here; the
  /// type is kept (its id, label and strategy stay renderable) but classifies
  /// nothing locally, which is exactly what the server-derived branch record
  /// already makes unnecessary.
  static final RegExp neverMatches = RegExp(r'$^');

  /// The single decode entry point for the pack's served type table, whose
  /// shape is the packaged topology verbatim. It never throws: it returns
  /// `null` for an entry whose shape is unusable, and degrades an
  /// uncompilable pattern to [neverMatches]. Every recovered problem is passed
  /// to [onError] so the caller can surface it without failing the connection.
  static BranchType? tryFromWire(
    Object? wire, {
    void Function(Object error)? onError,
  }) {
    if (wire is! Map) {
      onError?.call(FormatException('served branch type is not an object: $wire'));
      return null;
    }
    final entry = wire.cast<String, dynamic>();
    final id = entry['id'];
    if (id is! String || id.isEmpty) {
      onError?.call(FormatException('served branch type has no usable id: $wire'));
      return null;
    }
    final pattern = entry['match'] as Object?;
    RegExp match = neverMatches;
    if (pattern is String) {
      try {
        match = RegExp(pattern);
      } catch (error) {
        onError?.call(
          FormatException('served branch type "$id" has an uncompilable '
              'match pattern ($pattern): $error'),
        );
      }
    }
    return BranchType(
      id: id,
      label: entry['label'] is String ? entry['label'] as String : id,
      match: match,
      upstream: entry['upstream'],
      strategy: entry['strategy'] is String ? entry['strategy'] as String : null,
    );
  }
}

typedef UpstreamResolver = String? Function(String name, List<String> branches);

class AtlasConfig {
  AtlasConfig({
    required this.repoLabel,
    required this.root,
    required this.types,
    this.fallbackTypeId,
    Map<String, String>? parents,
    Map<String, String>? strategyLabels,
  })  : parents = parents ?? const {},
        strategyLabels = strategyLabels ??
            const {
              'merge': 'merge commit',
              'squash': 'squash & merge',
              'rebase': 'rebase',
            };

  final String repoLabel;
  final String root;
  final List<BranchType> types;

  /// Id of the type an unmatched branch is classified with; `null` falls back
  /// to the last declared type.
  final String? fallbackTypeId;

  final Map<String, String> parents;
  final Map<String, String> strategyLabels;

  /// Rebuild the pack's served type table, whose shape is the packaged
  /// topology verbatim. Decoding is total: an unusable entry is dropped and
  /// reported through [onError] rather than throwing, so a served table the
  /// client cannot fully decode can never abort the connection.
  static List<BranchType> typesFromWire(
    Object? wire, {
    void Function(Object error)? onError,
  }) {
    if (wire != null && wire is! List) {
      onError?.call(FormatException('served type table is not a list: $wire'));
      return const [];
    }
    final list = (wire as List?) ?? const [];
    final types = <BranchType>[];
    for (final entry in list) {
      final type = BranchType.tryFromWire(entry, onError: onError);
      if (type != null) {
        types.add(type);
      }
    }
    return types;
  }

  /// The demo repo maps each task to its milestone explicitly; a real repo
  /// would resolve via merge-base or a `task/<ms>/<name>` scheme.
  static const Map<String, String> _taskToMilestone = {
    'task/login-form': 'milestone/v2-auth',
    'task/oauth-google': 'milestone/v2-auth',
    'task/session-refresh': 'milestone/v2-auth',
    'task/stripe-webhook': 'milestone/v2-billing',
    'task/invoice-pdf': 'milestone/v2-billing',
    'task/index-worker': 'milestone/search-revamp',
    'task/typeahead': 'milestone/search-revamp',
  };

  /// The default "acme / web-platform" topology from the prototype.
  factory AtlasConfig.demo() {
    return AtlasConfig(
      repoLabel: 'acme / web-platform',
      root: 'master',
      types: [
        BranchType(
          id: 'master',
          label: 'Trunk',
          match: RegExp(r'^master$|^main$'),
          upstream: null,
          strategy: null,
        ),
        BranchType(
          id: 'develop',
          label: 'Integration',
          match: RegExp(r'^develop$'),
          upstream: 'master',
          strategy: 'merge',
        ),
        BranchType(
          id: 'milestone',
          label: 'Milestone',
          match: RegExp(r'^milestone/'),
          upstream: 'develop',
          strategy: 'merge',
        ),
        BranchType(
          id: 'task',
          label: 'Task',
          match: RegExp(r'^task/'),
          upstream: (String name, List<String> branches) =>
              _taskToMilestone[name] ?? 'develop',
          strategy: 'squash',
        ),
        BranchType(
          id: 'release',
          label: 'Release',
          match: RegExp(r'^release/'),
          upstream: 'master',
          strategy: 'merge',
        ),
        BranchType(
          id: 'hotfix',
          label: 'Hotfix',
          match: RegExp(r'^hotfix/'),
          upstream: 'master',
          strategy: 'merge',
        ),
      ],
    );
  }

  /// Classify a branch name to its type (matched top-to-bottom); falls back to
  /// the configured fallback type, or the last type when none is configured.
  BranchType typeFor(String name) {
    for (final type in types) {
      if (type.match.hasMatch(name)) {
        return type;
      }
    }
    return types.firstWhere(
      (type) => type.id == fallbackTypeId,
      orElse: () => types.last,
    );
  }

  /// Derive the parent branch name, honoring explicit overrides first.
  String? upstreamFor(String name, List<String> branchNames) {
    final override = parents[name];
    if (override != null) {
      return override;
    }
    final type = typeFor(name);
    final upstream = type.upstream;
    String? resolved;
    if (upstream is UpstreamResolver) {
      resolved = upstream(name, branchNames);
    } else if (upstream is String) {
      resolved = upstream;
    } else {
      resolved = null;
    }
    if (resolved != null && branchNames.contains(resolved)) {
      return resolved;
    }
    if (resolved == null) {
      return null;
    }
    // Fall back to the root trunk when the named upstream is absent.
    if (branchNames.contains(root) && name != root) {
      return root;
    }
    return null;
  }

  String? strategyFor(String name) => typeFor(name).strategy;

  /// The human label for a type already resolved elsewhere — on the WebSocket
  /// transport, the server-derived `type` on the branch record. The label comes
  /// from the served table, so renaming a type in the pack's topology changes
  /// the rendered text with no client rebuild. An unknown id renders as itself.
  String labelForType(String typeId) {
    for (final type in types) {
      if (type.id == typeId) {
        return type.label;
      }
    }
    return typeId;
  }

  /// The human label for a strategy already resolved elsewhere — on the
  /// WebSocket transport, the one the pack derived and put on the branch
  /// record. Nothing here re-classifies the branch to find it.
  String? labelForStrategy(String? strategy) {
    if (strategy == null) {
      return null;
    }
    return strategyLabels[strategy] ?? strategy;
  }
}
