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
  /// so set it once at the top. With `connectivity_plus`:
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
  OnlineSignal? _ownSignal;
  ControllerLifecycle? _lifecycle;

  @override
  void initState() {
    super.initState();
    _attachController();
    _attachLifecycle();
  }

  @override
  void didUpdateWidget(TrooperScope<C> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final value = widget._value;
    final isReplaced = value == null
        ? !_ownsController
        : _ownsController || !identical(value, _controller);
    if (isReplaced) {
      _detachLifecycle();
      _detachController();
      _attachController();
      _attachLifecycle();
    } else if (widget.pauseAfter != oldWidget.pauseAfter ||
        !identical(widget.online, oldWidget.online)) {
      _detachLifecycle();
      _attachLifecycle();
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
  }

  void _detachController() {
    if (!_ownsController) return;
    unawaited(guardController(_controller, _controller.dispose, 'disposing'));
  }

  void _attachLifecycle() {
    final online = widget.online;
    _ownSignal = online == null ? null : OnlineSignal(online);
    _lifecycle = ControllerLifecycle(
      _controller,
      pauseAfter: widget.pauseAfter,
      online: _ownSignal ?? _ProvidedController.closest(context)?.online,
    );
  }

  void _detachLifecycle() {
    _lifecycle?.dispose();
    _lifecycle = null;
    _ownSignal?.dispose();
    _ownSignal = null;
  }

  @override
  void dispose() {
    _detachLifecycle();
    _detachController();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final parent = _ProvidedController.closest(context);
    final builder = widget._builder;
    return _ProvidedController(
      controller: _controller,
      online: _ownSignal ?? parent?.online,
      parent: parent,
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
/// A controller can use the ones listed before it:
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
  /// Works in `build`, `initState` and callbacks alike. It does not rebuild
  /// the widget: the controller of a scope never changes, only its data does,
  /// and that is what `TrooperBuilder` watches.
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

  static _ProvidedController? closest(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_ProvidedController>();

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
