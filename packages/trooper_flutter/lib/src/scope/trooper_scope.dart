import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:trooper/trooper.dart';
import 'package:trooper_flutter/src/scope/controller_lifecycle.dart';
import 'package:trooper_flutter/src/scope/online_signal.dart';

/// Creates a [TrooperController] for a [TrooperScope].
typedef TrooperCreate<C extends TrooperController> =
    C Function(BuildContext context);

/// How long an app has to be out of sight before its controllers pause.
const Duration _defaultPauseAfter = Duration(seconds: 10);

/// Creates a [TrooperController], hands it to the widgets below and takes care
/// of its whole life: [TrooperController.initialize] on creation, pause and
/// resume with the app, dispose when the scope leaves the tree.
///
/// ```dart
/// void main() => runApp(
///   TrooperScope(
///     create: (context) => ArticleController(Api()),
///     child: const MyApp(),
///   ),
/// );
///
/// // Anywhere below, also in callbacks and initState:
/// final articles = context.trooper<ArticleController>();
/// ```
///
/// Place app-wide controllers above `MaterialApp`, so every route finds them.
/// For the controller of a single page use [TrooperScope.builder], which needs
/// no lookup. For several controllers use [MultiTrooperScope].
///
/// ### One controller per user
/// Give the scope a key that changes with the user. The old controller is
/// disposed together with all widgets that used it:
///
/// ```dart
/// TrooperScope(key: ValueKey(userId), create: ..., child: ...)
/// ```
class TrooperScope<C extends TrooperController> extends StatefulWidget {
  /// Creates a controller with [create] and provides it to [child].
  ///
  /// [create] runs once per scope. A rebuild with a different [create] keeps
  /// the existing controller; change the [key] to get a new one.
  const TrooperScope({
    required TrooperCreate<C> this.create,
    required Widget this.child,
    this.pauseAfter = _defaultPauseAfter,
    this.online,
    super.key,
  }) : _value = null,
       _builder = null;

  /// Creates a controller and passes it to [builder], fully typed.
  ///
  /// ```dart
  /// TrooperScope.builder(
  ///   create: (context) => EditController(context.trooper()),
  ///   builder: (context, edit) => EditPage(edit),
  /// )
  /// ```
  const TrooperScope.builder({
    required TrooperCreate<C> this.create,
    required Widget Function(BuildContext context, C controller) this._builder,
    this.pauseAfter = _defaultPauseAfter,
    this.online,
    super.key,
  }) : _value = null,
       child = null;

  /// Provides a controller that somebody else created, for example to a pushed
  /// route or from a service locator.
  ///
  /// The scope neither initializes nor disposes it. Set [pauseAfter] if nobody
  /// else pauses and resumes it with the app.
  const TrooperScope.value(
    C controller, {
    required Widget this.child,
    this.pauseAfter,
    this.online,
    super.key,
  }) : _value = controller,
       _builder = null,
       create = null;

  /// Creates the controller; `null` for [TrooperScope.value].
  final TrooperCreate<C>? create;

  /// The widgets that can use the controller; `null` for
  /// [TrooperScope.builder].
  final Widget? child;

  /// How long the app must be out of sight before the controller pauses, or
  /// `null` to never pause it.
  ///
  /// Out of sight means `AppLifecycleState.hidden`: another app or tab is in
  /// front, or the window is minimized. Merely losing focus does not count.
  /// The delay keeps connections open while the user briefly switches apps.
  final Duration? pauseAfter;

  /// Emits whether the device is online. When it comes back, everything that
  /// failed or disconnected loads again ([TrooperController.recover]).
  ///
  /// Scopes further down use the stream of the closest scope above by default,
  /// so set it once at the top. The scope listens once, when it is created.
  /// With `connectivity_plus`:
  ///
  /// ```dart
  /// online: Connectivity().onConnectivityChanged.map(
  ///   (results) => !results.contains(ConnectivityResult.none),
  /// )
  /// ```
  final Stream<bool>? online;

  final C? _value;
  final Widget Function(BuildContext context, C controller)? _builder;

  @override
  State<TrooperScope<C>> createState() => _TrooperScopeState<C>();
}

class _TrooperScopeState<C extends TrooperController>
    extends State<TrooperScope<C>> {
  late C _controller;
  late bool _ownsController;
  late ControllerLifecycle _lifecycle;
  OnlineSignal? _ownSignal;
  _ProvidedController? _parent;

  OnlineSignal? get _online => _ownSignal ?? _parent?.online;

  @override
  void initState() {
    super.initState();
    _attachController();
    // Last, so nothing stays behind if `create` throws.
    if (widget.online case final online?) _ownSignal = OnlineSignal.of(online);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Changes if this scope moves in the tree together with a navigator.
    _parent = _ProvidedController.closest(context);
    _lifecycle.online = _online;
  }

  @override
  void didUpdateWidget(TrooperScope<C> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final value = widget._value;
    final isReplaced = value == null
        ? !_ownsController
        : _ownsController || !identical(value, _controller);
    if (isReplaced) {
      _detachController();
      _attachController();
      _lifecycle.online = _online;
    } else {
      _lifecycle.pauseAfter = widget.pauseAfter;
    }
  }

  void _attachController() {
    final create = widget.create;
    _ownsController = create != null;
    _controller = create == null ? widget._value! : create(context);
    if (_ownsController) {
      unawaited(
        guardController(_controller, _controller.initialize, 'initializing'),
      );
    }
    _lifecycle = ControllerLifecycle(
      _controller,
      pauseAfter: widget.pauseAfter,
    );
  }

  void _detachController() {
    _lifecycle.dispose(resumes: !_ownsController);
    if (!_ownsController) return;
    unawaited(guardController(_controller, _controller.dispose, 'disposing'));
  }

  @override
  void dispose() {
    _detachController();
    _ownSignal?.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final builder = widget._builder;
    return _ProvidedController(
      controller: _controller,
      online: _online,
      parent: _parent,
      // Widgets below keep the controller they looked up, so a replaced one
      // needs new widgets.
      child: KeyedSubtree(
        key: ObjectKey(_controller),
        child: builder == null
            ? widget.child!
            : Builder(builder: (context) => builder(context, _controller)),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<C>('controller', _controller));
  }
}

/// Provides several controllers without nesting one [TrooperScope] per
/// controller.
///
/// A controller can use the ones listed before it. An entry may depend on a
/// condition; if the list changes, everything after the change starts anew:
///
/// ```dart
/// MultiTrooperScope(
///   create: [
///     (_) => AuthController(api),
///     (context) => FeedController(api, auth: context.trooper()),
///   ],
///   child: const MyApp(),
/// )
/// ```
class MultiTrooperScope extends StatelessWidget {
  /// Creates all controllers in list order and provides them to [child].
  const MultiTrooperScope({
    required this.create,
    required this.child,
    this.pauseAfter = _defaultPauseAfter,
    this.online,
    super.key,
  });

  /// Creates the controllers, in this order. They are disposed in reverse.
  final List<TrooperCreate<TrooperController>> create;

  /// The widgets that can use the controllers.
  final Widget child;

  /// See [TrooperScope.pauseAfter].
  final Duration? pauseAfter;

  /// See [TrooperScope.online].
  final Stream<bool>? online;

  @override
  Widget build(BuildContext context) {
    var result = child;
    for (var i = create.length - 1; i >= 0; i--) {
      result = TrooperScope<TrooperController>(
        // The type names the controller, so entries are not mixed up when the
        // list changes.
        key: ValueKey(create[i].runtimeType),
        create: create[i],
        pauseAfter: pauseAfter,
        // The other scopes find it in the first one.
        online: i == 0 ? online : null,
        child: result,
      );
    }
    return result;
  }
}

/// Finds the controllers of the [TrooperScope]s above.
extension TrooperContext on BuildContext {
  /// The closest [TrooperController] of type [C] above this widget.
  ///
  /// Works in `build`, `initState` and callbacks alike. It causes no rebuilds:
  /// the controller of a scope never changes, only its data does, and that is
  /// what `TrooperBuilder` watches.
  ///
  /// Prefer `build`. If you replace a scope above `MaterialApp`, for example
  /// for a new user, a navigator with a `navigatorKey` (as in go_router) keeps
  /// its pages. They look up the new controller in `build`, but a field that
  /// was set in `initState` still holds the old one.
  ///
  /// [C] is inferred where the target type is known, for example for a
  /// constructor argument. A controller also matches its supertypes, so a test
  /// can provide a fake.
  ///
  /// Throws a [FlutterError] that explains the fix if there is no such
  /// controller above.
  C trooper<C extends TrooperController>() {
    final closest = _ProvidedController.closest(this);
    // Not a useful question: every controller would match.
    if (C != TrooperController) {
      for (var scope = closest; scope != null; scope = scope.parent) {
        final controller = scope.controller;
        if (controller is C) return controller;
      }
    }
    throw _controllerNotFound<C>(this, closest);
  }
}

/// Carries a controller down the tree.
///
/// As an [InheritedTheme] it is also visible in dialogs, menus and bottom
/// sheets opened from below the scope, although these live in the navigator.
class _ProvidedController extends InheritedTheme {
  const _ProvidedController({
    required this.controller,
    required this.online,
    required this.parent,
    required super.child,
  });

  final TrooperController controller;
  final OnlineSignal? online;
  final _ProvidedController? parent;

  /// Finds the closest one, and has the widget rebuild if it moves below
  /// another scope.
  ///
  /// That happens with a `navigatorKey`: when the scope above `MaterialApp` is
  /// replaced for a new user, the navigator keeps its pages.
  static _ProvidedController? closest(BuildContext context) {
    final element = context
        .getElementForInheritedWidgetOfExactType<_ProvidedController>();
    if (element == null) return null;
    try {
      context.dependOnInheritedElement(element);
    } on FlutterError {
      // Debug mode forbids it in `initState`, where a rebuild would not run
      // the lookup again anyway.
    }
    return element.widget as _ProvidedController;
  }

  @override
  bool updateShouldNotify(_ProvidedController oldWidget) => false;

  @override
  Widget wrap(BuildContext context, Widget child) => _ProvidedController(
    controller: controller,
    online: online,
    parent: parent,
    child: child,
  );
}

FlutterError _controllerNotFound<C extends TrooperController>(
  BuildContext context,
  _ProvidedController? closest,
) {
  if (C == TrooperController) {
    return FlutterError.fromParts([
      ErrorSummary('context.trooper() was called without a controller type.'),
      ErrorHint(
        'Name the controller you need, for example:\n'
        '  final articles = context.trooper<ArticleController>();',
      ),
    ]);
  }
  final found = [
    for (var scope = closest; scope != null; scope = scope.parent)
      '${scope.controller.runtimeType}',
  ];
  return FlutterError.fromParts([
    ErrorSummary('No $C found above this ${context.widget.runtimeType}.'),
    ErrorDescription(
      found.isEmpty
          ? 'There is no TrooperScope above it.'
          : 'The TrooperScopes above it provide: ${found.join(', ')}.',
    ),
    if (_isProvidedElsewhere<C>())
      ErrorHint(
        'A TrooperScope with a $C exists, but in another part of the tree, '
        'usually another route. Move it above MaterialApp, or pass the '
        'controller on when you push the route:\n'
        '  final controller = context.trooper<$C>();\n'
        '  Navigator.of(context).push(\n'
        '    MaterialPageRoute<void>(\n'
        '      builder: (_) => TrooperScope.value(controller, child: ...),\n'
        '    ),\n'
        '  );',
      )
    else
      ErrorHint(
        'Create it above this widget:\n'
        '  TrooperScope(create: (context) => $C(...), child: ...)',
      ),
    context.describeElement('The lookup started at'),
  ]);
}

/// Searches the whole tree, so only in debug mode.
bool _isProvidedElsewhere<C extends TrooperController>() {
  var isFound = false;
  if (kDebugMode) {
    void visit(Element element) {
      if (isFound) return;
      final widget = element.widget;
      isFound = widget is _ProvidedController && widget.controller is C;
      if (!isFound) element.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
  }
  return isFound;
}
