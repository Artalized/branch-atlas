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

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/artalized/protocol.dart';
import '../data/failure_reason.dart';
import '../data/git_provider.dart';
import '../data/optimistic.dart';
import '../data/run_activity.dart';
import '../data/topology_config.dart';
import '../theme/atlas_theme.dart';
import '../theme/run_status.dart';
import 'atlas_status_bar.dart';
import 'branch_node.dart';
import 'branch_sidebar.dart';
import 'clean_up_dialog.dart';
import 'edge_painter.dart';
import 'graph_layout.dart';
import 'graph_minimap.dart';
import 'inspector_panel.dart';
import 'pressable.dart';
import 'run_activity_view.dart';
import 'settings_dialog.dart';

/// The Branch Atlas window, laid out like the Artalized client: the list of
/// branches on the left, the pan/zoom graph in the middle, the inspector of the
/// selected branch on the right, and a status bar along the bottom. It is a pure
/// function of `provider.getGraph()` plus in-flight action status — no git logic
/// lives here (the AC-005 contract).
class AtlasScreen extends StatefulWidget {
  const AtlasScreen({
    super.key,
    required this.provider,
    required this.executor,
    this.runActivity,
    this.serverUrl,
    this.onDisconnect,
  });

  final GitProvider provider;
  final GitExecutor executor;

  /// Live pipeline-run progress source. When present, the
  /// activity view renders each run's phases, typed nodes, streamed output, and
  /// inline HITL prompt correlated to the triggering branch. Null on the offline
  /// backend, which has no `runs.progress` stream.
  final RunActivityController? runActivity;

  /// The server that the branches come from; null for the demonstration.
  final String? serverUrl;

  /// Leaves the server and forgets the credential. Null where there is no
  /// connection to leave, as on the offline backend.
  final VoidCallback? onDisconnect;

  @override
  State<AtlasScreen> createState() => _AtlasScreenState();
}

class _AtlasScreenState extends State<AtlasScreen> {
  static const double minScale = 0.35;
  static const double maxScale = 2.4;
  // Below this, the names on the cards cannot be read.
  static const double _minFitScale = 0.6;
  // The share of the height that the inspector takes on a phone.
  static const double _sheetFraction = 0.52;
  // Below this width the two-pane desktop layout would squeeze the graph canvas
  // to zero (a 360dp phone minus the 360dp inspector), so we switch to a
  // full-width canvas with the inspector as a bottom sheet.
  static const double _wideBreakpoint = AppBreakpointWidths.compactMax;

  late final AtlasConfig _config;
  void Function()? _unsubscribe;
  Timer? _ticker;
  Timer? _flashTimer;

  List<Branch> _truth = [];
  final List<OptimisticAction> _actions = [];
  final List<_Notice> _notices = [];
  _Flash? _flash;
  String? _changedId;

  // Per-node view models. Each card is a ValueListenableBuilder on its own
  // notifier, so a live drift (or pulse) that changes one branch rebuilds ONLY
  // that card (~1ms) instead of a setState re-running the whole widget tree
  // (~14ms, and a dropped frame when it lands mid-drag). A notifier fires only
  // when its node's _NodeView actually changes (value equality).
  final Map<String, ValueNotifier<_NodeView>> _nodeViews = {};
  // Bumped on any model/selection change so only the inspector panel rebuilds
  // off the hot drift path; the canvas, edges, and header are left untouched.
  final ValueNotifier<int> _modelRevision = ValueNotifier<int>(0);

  String? _selectedId;
  String _query = '';
  bool _live = false;
  // The "synced Xs ago" clock ticks every second. Held in its own notifier so
  // the tick updates ONLY the header label — never a setState that would rebuild
  // and re-raster the whole canvas once per second (a periodic pan hitch).
  final ValueNotifier<int> _elapsed = ValueNotifier<int>(0);
  bool _ready = false;

  // Pan/zoom transform lives in a ValueNotifier rather than plain fields so a
  // drag or zoom updates ONLY the Transform layer (via the ValueListenableBuilder
  // in `_canvas`) instead of triggering a full-tree setState that rebuilds the
  // scene, every node, both painters, the header, and the inspector each frame.
  final ValueNotifier<_ViewTransform> _view =
      ValueNotifier<_ViewTransform>(const _ViewTransform(0, 0, 1));

  final GlobalKey<ScaffoldState> _scaffold = GlobalKey<ScaffoldState>();

  // Whether the window is as narrow as a phone.
  bool _narrow = false;

  GraphLayout _layout = GraphLayout.build(const []);
  // Signature of the parent/child topology the current `_layout` was built from.
  // A live drift only changes ahead/behind counts, never topology, so we reuse
  // the existing layout (and its identity) instead of recomputing it each tick.
  String _topologyKey = '';
  Size _viewport = Size.zero;
  int _actionCounter = 0;
  int _tickCounter = 0;

  @override
  void initState() {
    super.initState();
    _config = widget.provider.getConfig();
    final graph = widget.provider.getGraph();
    _truth = graph.branches;
    _layout = GraphLayout.build(graph.branches);
    _topologyKey = _topologyKeyFor(graph.branches);
    _syncNodeViews();
    _ready = true;
    _unsubscribe = widget.provider.subscribe(_onGraph);
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  // The active theme, for the parts of the screen that a layout callback builds.
  late AtlasTokens _tokens;
  AppColorRamp get _colors => _tokens.colors;
  TextStyle get _caption =>
      AppTypeScale.caption.copyWith(color: _colors.textMuted);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tokens = context.tokens;
  }

  @override
  void dispose() {
    _unsubscribe?.call();
    _ticker?.cancel();
    _flashTimer?.cancel();
    _view.dispose();
    _elapsed.dispose();
    for (final notifier in _nodeViews.values) {
      notifier.dispose();
    }
    _modelRevision.dispose();
    super.dispose();
  }

  void _onGraph(Graph graph) {
    if (!mounted) {
      return;
    }
    final topologyKey = _topologyKeyFor(graph.branches);
    _truth = graph.branches;
    if (topologyKey != _topologyKey) {
      // Structure changed: rebuild the (expensive) tidy-tree layout and the
      // node widget list via a full rebuild.
      _topologyKey = topologyKey;
      _layout = GraphLayout.build(graph.branches, narrow: _narrow);
      _syncNodeViews();
      setState(() => _ready = true);
    } else {
      // Count-only drift (the live-mode hot path): update just the affected
      // node notifiers and the inspector. No setState — the canvas layer,
      // edges and header are never rebuilt or re-rastered.
      _ready = true;
      _syncNodeViews();
      _notifyModel();
    }
  }

  void _notifyModel() {
    _modelRevision.value = _modelRevision.value + 1;
  }

  /// Recompute each node's view model from current truth/actions/selection/
  /// query/pulse state and push it to that node's notifier. A notifier fires
  /// only when its node's view actually changed, and notifiers are created or
  /// removed as the topology gains or loses branches.
  void _syncNodeViews() {
    final displayed = _displayed;
    final query = _query.toLowerCase();
    _nodeViews.removeWhere((id, notifier) {
      if (displayed.containsKey(id)) {
        return false;
      }
      notifier.dispose();
      return true;
    });
    for (final branch in displayed.values) {
      final view = _NodeView(
        branch: branch,
        selected: _selectedId == branch.id,
        evaluating: _isBusy(branch.id),
        pulse: _pulseFor(branch.id),
        dimmed: query.isNotEmpty && !branch.name.toLowerCase().contains(query),
      );
      final existing = _nodeViews[branch.id];
      if (existing == null) {
        _nodeViews[branch.id] = ValueNotifier<_NodeView>(view);
      } else {
        existing.value = view;
      }
    }
  }

  static String _topologyKeyFor(List<Branch> branches) {
    final buffer = StringBuffer();
    for (final branch in branches) {
      buffer
        ..write(branch.id)
        ..write('>')
        ..write(branch.parentId)
        ..write('|');
    }
    return buffer.toString();
  }

  // ---- displayed model -----------------------------------------------------
  Map<String, Branch> get _displayed => Optimistic.displayed(_truth, _actions);

  bool _isBusy(String id) => _actions.any((a) => a.branchId == id);

  String _nextActionId() => 'a${++_actionCounter}';

  // ---- optimistic action loop ---------------------------------------------
  void _runAction(String kind, List<String> ids) {
    for (final id in ids) {
      if (_isBusy(id)) {
        continue;
      }
      final branch = _displayed[id];
      if (branch == null || branch.parentId == null) {
        continue;
      }
      if (kind == 'integrate' && !(branch.ahead > 0)) {
        continue;
      }
      if (kind == 'update' && (branch.merged || !(branch.behind > 0))) {
        continue;
      }
      final actionId = _nextActionId();
      final patch = Optimistic.predict(kind, id, _displayed);
      _actions.add(OptimisticAction(
        id: actionId,
        kind: kind,
        branchId: id,
        patch: patch,
      ));
      _syncNodeViews();
      _notifyModel();
      // The activity panel appears/updates with the spinner, so a rebuild is
      // needed here (a user-initiated, low-frequency path).
      setState(() {});
      final call = kind == 'integrate'
          ? widget.executor.integrate(id)
          : widget.executor.update(id);
      call.then((_) => _settle(actionId, id, kind)).catchError(
            (Object error) => _settle(actionId, id, kind, error: error),
          );
    }
  }

  Future<void> _cleanUp() async {
    if (_isBusy(kMergedBranches)) {
      return;
    }
    final chosen = await showDialog<List<String>>(
      context: context,
      builder: (_) => CleanUpDialog(
        branches: [
          for (final branch in _truth)
            if (branch.merged) branch,
        ],
      ),
    );
    if (chosen == null || chosen.isEmpty || !mounted) {
      return;
    }
    const kind = PipelineKind.cleanUp;
    final actionId = _nextActionId();
    _actions.add(OptimisticAction(
      id: actionId,
      kind: kind,
      branchId: kMergedBranches,
      patch: const {},
    ));
    _scaffold.currentState?.closeDrawer();
    setState(() {});
    try {
      await widget.executor.cleanUp(chosen);
      _settle(actionId, kMergedBranches, kind);
    } catch (error) {
      _settle(actionId, kMergedBranches, kind, error: error);
    }
  }

  void _settle(String actionId, String branchId, String kind, {Object? error}) {
    if (!mounted) {
      return;
    }
    _actions.removeWhere((a) => a.id == actionId);
    if (error != null) {
      // It stays until it is closed: the person may have looked away while the
      // run was busy.
      _notices.add(_Notice(
        switch (kind) {
          PipelineKind.integrate =>
            '${_shortById(branchId)} was not integrated',
          PipelineKind.update => '${_shortById(branchId)} was not updated',
          _ => 'The merged branches were not deleted',
        },
        failureReason(error),
      ));
      _flash = _Flash(branchId, PulseKind.fail);
    } else {
      _flash = _Flash(branchId, PulseKind.ok);
    }
    _syncNodeViews();
    _notifyModel();
    // The activity panel (spinner removal / notice) lives in the canvas Stack,
    // so this user-initiated, low-frequency settle rebuilds it via setState.
    setState(() {});
    // Coalesce the flash-clear timer: cancel any pending clear so a later settle
    // that lands within 1200ms of an earlier one does not have its pulse cut
    // short by the earlier settle's clear firing (matches the prototype's single
    // clearTimeout-style flash timer). The clear updates only the flashed node's
    // notifier — no full rebuild.
    _flashTimer?.cancel();
    _flashTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) {
        _flash = null;
        _syncNodeViews();
      }
    });
  }

  String _shortById(String id) {
    if (id == kMergedBranches) {
      return 'merged branches';
    }
    for (final branch in _truth) {
      if (branch.id == id) {
        return shortBranchName(branch.name);
      }
    }
    return id;
  }

  // ---- live drift ----------------------------------------------------------
  void _tick() {
    if (!mounted) {
      return;
    }
    _elapsed.value += 1;
    if (_live) {
      _tickCounter += 1;
      if (_tickCounter % 3 == 0) {
        final provider = widget.provider;
        if (provider is LiveSimulator) {
          // Offline mock: synthesize one drift, which fires _onGraph
          // synchronously (data) and syncs node views.
          final changed = (provider as LiveSimulator).drift();
          _elapsed.value = 0;
          _changedId = changed;
          // Apply the live pulse to just the changed node — no setState.
          _syncNodeViews();
          _notifyModel();
          Timer(const Duration(milliseconds: 1400), () {
            if (mounted) {
              _changedId = null;
              _syncNodeViews();
            }
          });
        } else {
          // WebSocket-backed: live deltas arrive over the subscription and drive
          // _onGraph independently; here we only reset the "synced Xs ago" clock.
          _elapsed.value = 0;
        }
      }
    }
  }

  // ---- view transform ------------------------------------------------------
  double _clamp(double v, double lo, double hi) =>
      v < lo ? lo : (v > hi ? hi : v);

  void _fitView() {
    final w = _viewport.width;
    final h = _viewport.height;
    // Guard against a not-yet-laid-out or degenerate viewport: a zero/tiny
    // width made `(w - 90)` negative, producing a negative scale that flipped
    // the whole graph off-screen (the phone "no branches" bug).
    if (w <= 1 || h <= 1) {
      return;
    }
    final canvas = _layout.canvasSize;
    // Fit the entire graph into the viewport (both axes) and center it.
    final fitted = [w / canvas.width, h / canvas.height, 1.0]
        .reduce((a, b) => a < b ? a : b);
    if (fitted >= _minFitScale) {
      _view.value = _ViewTransform(
        (w - canvas.width * fitted) / 2,
        (h - canvas.height * fitted) / 2,
        fitted,
      );
      return;
    }
    // A graph too large for that opens readable instead, at its trunk. The map
    // shows the rest.
    final trunk = _layout.rectFor(
        _truth
        .firstWhere((branch) => branch.parentId == null,
            orElse: () => _truth.first)
        .id);
    _view.value = _ViewTransform(
      w / 2 - trunk.center.dx * _minFitScale,
      0,
      _minFitScale,
    );
  }

  /// The height of the canvas that the inspector does not cover.
  double get _uncoveredHeight => _narrow && _selectedId != null
      ? _viewport.height * (1 - _sheetFraction)
      : _viewport.height;

  Rect get _visibleScene {
    final view = _view.value;
    return Offset(-view.tx, -view.ty) / view.scale & _viewport / view.scale;
  }

  bool get _isEverythingVisible {
    final visible = _visibleScene;
    return _layout.rects.every((card) =>
        visible.contains(card.topLeft) && visible.contains(card.bottomRight));
  }

  void _centreOn(Offset point) {
    final scale = _view.value.scale;
    _view.value = _ViewTransform(
      _viewport.width / 2 - point.dx * scale,
      _uncoveredHeight / 2 - point.dy * scale,
      scale,
    );
  }

  /// Moves the view only when the branch is not entirely in it.
  void _reveal(String id) {
    final view = _view.value;
    final card = _layout.rectFor(id);
    final onScreen = card.topLeft * view.scale + Offset(view.tx, view.ty) &
        card.size * view.scale;
    final visible = Offset.zero & Size(_viewport.width, _uncoveredHeight);
    if (!visible.contains(onScreen.topLeft) ||
        !visible.contains(onScreen.bottomRight)) {
      _centreOn(card.center);
    }
  }

  void _zoomBy(double factor) {
    final w = _viewport.width;
    final h = _viewport.height;
    final current = _view.value;
    final ns = _clamp(current.scale * factor, minScale, maxScale);
    final k = ns / current.scale;
    _view.value = _ViewTransform(
      w / 2 - (w / 2 - current.tx) * k,
      h / 2 - (h / 2 - current.ty) * k,
      ns,
    );
  }

  void _zoomToCursor(double mx, double my, double factor) {
    final current = _view.value;
    final ns = _clamp(current.scale * factor, minScale, maxScale);
    final k = ns / current.scale;
    _view.value = _ViewTransform(
      mx - (mx - current.tx) * k,
      my - (my - current.ty) * k,
      ns,
    );
  }

  void _onPanUpdate(DragUpdateDetails details) {
    final current = _view.value;
    _view.value = _ViewTransform(
      current.tx + details.delta.dx,
      current.ty + details.delta.dy,
      current.scale,
    );
  }

  void _select(String id) {
    _selectedId = id;
    _syncNodeViews(); // update the selected flag on the affected cards
    _notifyModel(); // refresh the inspector
    // The ancestry-highlight edges are painted in the canvas Stack, so selection
    // rebuilds the scene once (a user tap, not a hot path).
    setState(() {});
    // Once the inspector has taken its place.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _selectedId == id) {
        _reveal(id);
      }
    });
  }

  // ---- test hooks ----------------------------------------------------------
  @visibleForTesting
  double get scaleForTest => _view.value.scale;

  @visibleForTesting
  void zoomToCursorForTest(double mx, double my, double factor) =>
      _zoomToCursor(mx, my, factor);

  @visibleForTesting
  void centreOnForTest(String id) => _centreOn(_layout.rectFor(id).center);

  @visibleForTesting
  void selectForTest(String id) => _select(id);

  @visibleForTesting
  void settleForTest(String branchId, {Object? error}) =>
      _settle(_nextActionId(), branchId, 'integrate', error: error);

  @visibleForTesting
  PulseKind pulseForTest(String id) => _pulseFor(id);

  Set<String> _ancestryEdges() {
    final id = _selectedId;
    if (id == null) {
      return const {};
    }
    final byId = {for (final b in _truth) b.id: b};
    final edges = <String>{};
    var current = byId[id];
    while (current != null && current.parentId != null) {
      edges.add(EdgePainter.edgeKey(current.parentId!, current.id));
      current = byId[current.parentId];
    }
    return edges;
  }

  PulseKind _pulseFor(String id) {
    if (_flash != null && _flash!.branchId == id) {
      return _flash!.kind;
    }
    if (_changedId == id) {
      return PulseKind.live;
    }
    return PulseKind.none;
  }

  /// The layout depends on whether the window is narrow, so a window that
  /// becomes narrow, or a phone that is turned, gets another one.
  void _adaptLayout({required bool narrow}) {
    if (narrow == _narrow) {
      return;
    }
    _narrow = narrow;
    _layout = GraphLayout.build(_truth, narrow: narrow);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _fitView();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final wide = width >= _wideBreakpoint;
        final hasSidebar = width >= AppBreakpointWidths.expandedMin;
        _adaptLayout(narrow: !wide);
        return PopScope(
          canPop: _selectedId == null,
          onPopInvokedWithResult: _onBack,
          child: Scaffold(
            key: _scaffold,
            // It would take the drags that start at the edge of the graph.
            drawerEnableOpenDragGesture: false,
            drawer: hasSidebar
                ? null
                : Drawer(
                    shape: const RoundedRectangleBorder(),
                    backgroundColor: _colors.surface,
                    child: SafeArea(child: _sidebar()),
                  ),
            body: Column(
              children: [
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (hasSidebar)
                        Container(
                          width: AppSpacing.sidebarWidth,
                          foregroundDecoration: BoxDecoration(
                            border:
                                Border(right: BorderSide(color: _colors.line)),
                          ),
                          child: _sidebar(),
                        ),
                      Expanded(
                        child: Column(
                          children: [
                            _toolbar(hasSidebar),
                            Expanded(child: wide ? _panes() : _stackedPanes()),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                AtlasStatusBar(
                  serverUrl: widget.serverUrl,
                  branchCount: _truth.length,
                  runActivity: widget.runActivity,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Back closes what lies over the graph before it leaves the app.
  void _onBack(bool didPop, Object? result) {
    if (didPop) {
      return;
    }
    final scaffold = _scaffold.currentState;
    if (scaffold?.isDrawerOpen ?? false) {
      scaffold!.closeDrawer();
    } else {
      _deselect();
    }
  }

  void _deselect() {
    _selectedId = null;
    _syncNodeViews();
    _notifyModel();
    setState(() {}); // ancestry edges repaint
  }

  Widget _panes() => Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _canvas()),
          if (_selectedId != null) _inspector(),
        ],
      );

  // On a phone the graph fills the width, and the inspector slides over it.
  Widget _stackedPanes() => LayoutBuilder(
        builder: (context, constraints) => Stack(
          children: [
            Positioned.fill(child: _canvas()),
            if (_selectedId != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _bottomSheetInspector(constraints.maxHeight),
              ),
          ],
        ),
      );

  Widget _sidebar() => ValueListenableBuilder<int>(
        valueListenable: _modelRevision,
        builder: (context, _, _) => BranchSidebar(
          branches: _displayed.values.toList(),
          config: _config,
          query: _query,
          selectedId: _selectedId,
          onQuery: (query) {
            _query = query;
            _syncNodeViews();
            _notifyModel();
          },
          onSelect: (id) {
            _scaffold.currentState?.closeDrawer();
            _select(id);
          },
          onCleanUp: _cleanUp,
        ),
      );

  Widget _toolbar(bool hasSidebar) {
    final bar = Container(
      constraints: BoxConstraints(
          minHeight: _narrow
              ? AppSpacing.listRowHeightPhone
              : AppSpacing.toolbarHeight),
      padding: EdgeInsets.only(
        left: hasSidebar ? AppSpacing.lg : AppSpacing.sm,
        right: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: _colors.line)),
      ),
      child: Row(
        children: [
          if (!hasSidebar) ...[
            IconButton(
              onPressed: () => _scaffold.currentState?.openDrawer(),
              tooltip: 'Branches',
              icon: const Icon(Icons.menu, size: AppIconSize.rail),
            ),
            const SizedBox(width: AppSpacing.sm),
          ],
          Expanded(child: hasSidebar ? _breadcrumb() : _title()),
          if (_simulatesUpdates) ...[
            if (hasSidebar) ...[
              _syncLabel(),
              const SizedBox(width: AppSpacing.md),
            ],
            _livePill(),
            const SizedBox(width: AppSpacing.sm),
          ],
          IconButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => const SettingsDialog(),
            ),
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
          ),
          if (widget.onDisconnect != null)
            IconButton(
              onPressed: _confirmDisconnect,
              tooltip: 'Disconnect',
              icon: const Icon(Icons.logout),
            ),
        ],
      ),
    );
    // The colour fills behind the status bar; SafeArea insets the bar content
    // below it so the title isn't drawn under the status-bar icons.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: _isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: ColoredBox(
        color: _colors.canvas,
        child: SafeArea(bottom: false, child: bar),
      ),
    );
  }

  /// Asks first: Artalized shows a credential once, so a user who did not keep
  /// it needs a new one.
  Future<void> _confirmDisconnect() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.card),
          side: BorderSide(color: _colors.line),
        ),
        title: const Text('Disconnect from the server?'),
        content: const Text('Branch Atlas forgets the credential. To connect '
            'again, you need to enter one.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Disconnect'),
          ),
        ],
      ),
    );
    if (confirmed ?? false) {
      widget.onDisconnect?.call();
    }
  }

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;

  Widget _title() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Branch Atlas',
              style: AppTypeScale.narration.copyWith(color: _colors.text),
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
          Text(_config.repoLabel,
              style: _caption, maxLines: 1, overflow: TextOverflow.ellipsis),
        ],
      );

  Widget _breadcrumb() {
    final id = _selectedId;
    final current = AppTypeScale.body.copyWith(color: _colors.text);
    return Row(
      children: [
        Flexible(
          child: Text(
            _config.repoLabel,
            style: id == null
                ? current
                : current.copyWith(color: _colors.textMuted),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (id != null) ...[
          Icon(Icons.chevron_right,
              size: AppIconSize.row, color: _colors.textMuted),
          Flexible(
            child: Text(_displayed[id]?.name ?? id,
                style: current, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ],
      ],
    );
  }

  // A server pushes every change by itself, so only the offline demonstration
  // has something to start and pause.
  bool get _simulatesUpdates => widget.provider is LiveSimulator;

  // Only this label rebuilds each second; the canvas is untouched by the tick.
  Widget _syncLabel() {
    if (!_live) {
      return Text('updates paused', style: _caption);
    }
    return ValueListenableBuilder<int>(
      valueListenable: _elapsed,
      builder: (context, secs, _) =>
          Text('synced ${secs}s ago', style: _caption),
    );
  }

  // The state of the connection, so it carries neither the accent nor a status
  // hue: a filled dot is live, a hollow one is not.
  Widget _livePill() {
    final color = _live ? _colors.text : _colors.textMuted;
    return Pressable(
      onTap: () {
        setState(() => _live = !_live);
        _elapsed.value = 0;
      },
      borderRadius: _controlRadius,
      child: Container(
        constraints: BoxConstraints(minHeight: controlHeight),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        decoration: BoxDecoration(
          color: _colors.raised,
          borderRadius: _controlRadius,
          border: Border.all(color: _colors.lineStrong),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: AppSpacing.sm,
              height: AppSpacing.sm,
              decoration: BoxDecoration(
                color: _live ? color : null,
                border: Border.all(color: color),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Text(_live ? 'Live' : 'Go live',
                style: AppTypeScale.label.copyWith(color: color)),
          ],
        ),
      ),
    );
  }

  Widget _canvas() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        if (size != _viewport) {
          _viewport = size;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final v = _view.value;
            if (mounted && v.scale == 1 && v.tx == 0 && v.ty == 0) {
              _fitView();
            }
          });
        }
        if (!_ready) {
          return Center(
            child: Text('Connecting to repository…',
                style: _caption),
          );
        }
        return Listener(
          onPointerSignal: (event) {
            if (event is PointerScrollEvent) {
              final factor = event.scrollDelta.dy < 0 ? 1.11 : 0.9;
              _zoomToCursor(
                  event.localPosition.dx, event.localPosition.dy, factor);
            }
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanUpdate: _onPanUpdate,
            child: ClipRect(
              child: Stack(
                children: [
                  // The scene is the full graph canvas, intentionally LARGER
                  // than the viewport pane. OverflowBox lets it take its natural
                  // canvasSize instead of being clamped to the pane's width
                  // constraint — without it, every node positioned past the pane
                  // width was clipped (the "right half of the canvas is empty"
                  // bug on narrow layouts). The Transform scales/pans this full
                  // scene within the ClipRect. It has to be inside the
                  // OverflowBox: that box is as large as the pane and ignores
                  // taps outside itself, so it must see them where they land on
                  // the screen and not where they land in the scene.
                  OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: 0,
                    maxWidth: double.infinity,
                    minHeight: 0,
                    maxHeight: double.infinity,
                    child: ValueListenableBuilder<_ViewTransform>(
                      valueListenable: _view,
                      child: SizedBox(
                        key: const ValueKey<String>('graph-scene'),
                        width: _layout.canvasSize.width,
                        height: _layout.canvasSize.height,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: CustomPaint(
                                painter: EdgePainter(
                                  branches: _displayed.values.toList(),
                                  layout: _layout,
                                  ancestryEdgeIds: _ancestryEdges(),
                                  colors: _colors,
                                ),
                              ),
                            ),
                            ..._nodeWidgets(),
                          ],
                        ),
                      ),
                      builder: (context, view, child) {
                        return Transform(
                          transform: Matrix4.identity()
                            ..translateByDouble(view.tx, view.ty, 0, 1)
                            ..scaleByDouble(view.scale, view.scale, 1, 1),
                          child: child,
                        );
                      },
                    ),
                  ),
                  Positioned(
                    right: AppSpacing.md,
                    top: AppSpacing.md,
                    child: _minimap(),
                  ),
                  Positioned(
                    right: AppSpacing.md,
                    bottom: AppSpacing.md,
                    child: _zoomControls(),
                  ),
                  if (widget.runActivity != null ||
                      _actions.isNotEmpty ||
                      _notices.isNotEmpty)
                    Positioned(
                      top: AppSpacing.lg,
                      left: AppSpacing.lg,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: _viewport.height - 2 * AppSpacing.lg,
                        ),
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.runActivity != null)
                                RunActivityView(
                                  controller: widget.runActivity!,
                                  branchLabel: _shortById,
                                ),
                              if (_actions.isNotEmpty || _notices.isNotEmpty)
                                _activityPanel(),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _nodeWidgets() {
    final result = <Widget>[];
    for (final branch in _displayed.values) {
      final id = branch.id;
      final notifier = _nodeViews[id];
      if (notifier == null) {
        continue;
      }
      final pos = _layout.positionFor(id);
      result.add(Positioned(
        key: ValueKey<String>(id),
        left: pos.dx,
        top: pos.dy,
        // Each node is its own repaint layer AND its own rebuild scope: a drift
        // fires only the affected node's notifier, so only that one card
        // rebuilds and repaints — the edges and neighbours are untouched.
        child: RepaintBoundary(
          child: ValueListenableBuilder<_NodeView>(
            valueListenable: notifier,
            builder: (context, view, _) => BranchNodeCard(
              branch: view.branch,
              typeLabel: _config.labelForType(view.branch.type),
              parentName: view.branch.parentId == null
                  ? null
                  : _shortById(view.branch.parentId!),
              selected: view.selected,
              evaluating: view.evaluating,
              pulse: view.pulse,
              dimmed: view.dimmed,
              onTap: () => _select(id),
            ),
          ),
        ),
      ));
    }
    return result;
  }

  BoxDecoration get _floating => BoxDecoration(
        color: _colors.card,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: _colors.lineStrong),
      );

  Widget _minimap() => ValueListenableBuilder<_ViewTransform>(
        valueListenable: _view,
        builder: (context, _, _) => _isEverythingVisible
            ? const SizedBox.shrink()
            : GraphMinimap(
                layout: _layout,
                visible: _visibleScene,
                onNavigate: _centreOn,
                size: _narrow ? const Size(104, 78) : const Size(160, 120),
              ),
      );

  Widget _zoomControls() {
    return Material(
      color: _colors.surface,
      elevation: AppElevation.raised,
      borderRadius: _controlRadius,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _zoomButton(Icons.remove, 'Zoom out', () => _zoomBy(1 / 1.2)),
          ValueListenableBuilder<_ViewTransform>(
            valueListenable: _view,
            builder: (context, view, _) => Text(
              '${(view.scale * 100).round()}%',
              style: AppTypeScale.sectionLabel.copyWith(color: _colors.text),
            ),
          ),
          _zoomButton(Icons.add, 'Zoom in', () => _zoomBy(1.2)),
          _zoomButton(Icons.fit_screen, 'Fit to view', _fitView),
        ],
      ),
    );
  }

  Widget _zoomButton(IconData icon, String tooltip, VoidCallback onTap) =>
      IconButton(icon: Icon(icon), tooltip: tooltip, onPressed: onTap);

  Widget _activityPanel() {
    final running = _tokens.runStatus(RunState.running);
    final failed = _tokens.runStatus(RunState.failed);
    return Container(
      width: 300,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: _floating,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.sm,
        children: [
          for (final action in _actions)
            Row(
              children: [
                SizedBox.square(
                  dimension: AppSpacing.md,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: running.fill),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    switch (action.kind) {
                      PipelineKind.integrate =>
                        'Integrate ${_shortById(action.branchId)} · Evaluating…',
                      PipelineKind.update =>
                        'Update ${_shortById(action.branchId)} · Evaluating…',
                      _ => 'Deleting merged branches…',
                    },
                    style: _caption,
                  ),
                ),
              ],
            ),
          for (final notice in _notices)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(failed.icon, size: AppIconSize.row, color: failed.fill),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(notice.title,
                          style:
                              AppTypeScale.label.copyWith(color: failed.text)),
                      Text(notice.reason,
                          maxLines: 8,
                          overflow: TextOverflow.ellipsis,
                          style: _caption),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => setState(() => _notices.remove(notice)),
                  tooltip: 'Dismiss',
                  icon: const Icon(Icons.close, size: AppIconSize.row),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _inspector({double width = 360}) {
    // The inspector reflects the selected branch, so it rebuilds off the cheap
    // model-revision notifier (a drift bumps it) rather than a full-tree
    // setState — keeping node/canvas rebuilds out of the drift path.
    return ValueListenableBuilder<int>(
      valueListenable: _modelRevision,
      builder: (context, _, _) {
        final id = _selectedId;
        final branch = id == null ? null : _displayed[id];
        final parent = branch?.parentId == null
            ? null
            : _displayed[branch!.parentId!];
        return InspectorPanel(
          width: width,
          branch: branch,
          parent: parent,
          config: _config,
          commits: id == null ? const [] : widget.provider.getCommits(id),
          busy: id != null && _isBusy(id),
          onIntegrate: () => _runAction('integrate', [id!]),
          onUpdate: () => _runAction('update', [id!]),
          onClose: _deselect,
        );
      },
    );
  }

  // Narrow-screen inspector: a full-width bottom sheet shown only when a node is
  // selected. Reuses the same InspectorPanel content, sized to fill the width
  // and capped in height so its commit list scrolls.
  Widget _bottomSheetInspector(double maxHeight) {
    return Material(
      color: _colors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppRadius.phoneCard)),
        side: BorderSide(color: _colors.lineStrong),
      ),
      // A fixed-fraction height gives the inspector's scroll view a bounded
      // height (via Expanded) so its commit list scrolls instead of overflowing.
      child: SizedBox(
        height: maxHeight * _sheetFraction,
        // Inset the bottom so the sheet content clears the gesture nav bar.
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(top: AppSpacing.sm),
                decoration: BoxDecoration(
                  color: _colors.lineStrong,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Expanded(child: _inspector(width: double.infinity)),
            ],
          ),
        ),
      ),
    );
  }
}

const BorderRadius _controlRadius =
    BorderRadius.all(Radius.circular(AppRadius.control));

class _Notice {
  _Notice(this.title, this.reason);
  final String title;
  final String reason;
}

class _Flash {
  _Flash(this.branchId, this.kind);
  final String branchId;
  final PulseKind kind;
}

/// Immutable pan/zoom state driving the canvas Transform. Held in a
/// ValueNotifier so pan/zoom updates repaint only the Transform layer.
class _ViewTransform {
  const _ViewTransform(this.tx, this.ty, this.scale);
  final double tx;
  final double ty;
  final double scale;
}

/// Immutable per-node view model. Equality is by the RENDER-relevant fields
/// only (branch counts/labels + the visual flags), so a node's notifier fires
/// exclusively when something the card actually draws has changed — a fresh
/// Branch instance with identical values does not trigger a rebuild.
class _NodeView {
  const _NodeView({
    required this.branch,
    required this.selected,
    required this.evaluating,
    required this.pulse,
    required this.dimmed,
  });

  final Branch branch;
  final bool selected;
  final bool evaluating;
  final PulseKind pulse;
  final bool dimmed;

  @override
  bool operator ==(Object other) =>
      other is _NodeView &&
      other.selected == selected &&
      other.evaluating == evaluating &&
      other.pulse == pulse &&
      other.dimmed == dimmed &&
      other.branch.id == branch.id &&
      other.branch.name == branch.name &&
      other.branch.type == branch.type &&
      other.branch.parentId == branch.parentId &&
      other.branch.ahead == branch.ahead &&
      other.branch.behind == branch.behind &&
      other.branch.merged == branch.merged;

  @override
  int get hashCode => Object.hash(
        selected,
        evaluating,
        pulse,
        dimmed,
        branch.id,
        branch.name,
        branch.type,
        branch.parentId,
        branch.ahead,
        branch.behind,
        branch.merged,
      );
}
