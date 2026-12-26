import 'dart:async';

import 'package:trooper_bloc/trooper_bloc.dart';

/// Derivation supplied by a test.
typedef Derive =
    FutureOr<MatchResult> Function(
      List<Watched<String>> sources,
      Emit<String> emit,
    );

/// Emits the loaded data of all sources joined by `+`.
MatchResult joinLoaded(List<Watched<String>> sources, Emit<String> emit) {
  if (!sources.every((source) => source.hasData)) return .unhandled;
  emit(sources.map((source) => source.dataOrNull).join('+'));
  return .handled;
}

/// Tubit over text sources whose derivation is supplied by the test.
class TextTubit extends Tubit<String> {
  TextTubit(
    this.accessors, {
    this.derive = joinLoaded,
    this.failure = _emitError,
  }) : super('init');

  final List<Accessor<String, ()>> accessors;
  final Derive derive;
  final void Function(Object error, Emit<String> emit) failure;
  final errors = <Object>[];

  late final List<Watched<String>> watched = [
    for (final accessor in accessors) watch(accessor),
  ];

  @override
  List<Watched<Object?>> get sources => watched;

  @override
  FutureOr<MatchResult> matchSources(Emit<String> emit) =>
      derive(watched, emit);

  @override
  void onAnyLoading(Emit<String> emit) => emit('loading');

  @override
  void onAnyError(Object error, StackTrace? stackTrace, Emit<String> emit) =>
      failure(error, emit);

  @override
  void onError(Object error, StackTrace stackTrace) {
    errors.add(error);
    super.onError(error, stackTrace);
  }
}

/// Runs [action] inside an event handler of [TextTloc].
final class RunEvent extends TlocEvent {
  const RunEvent(this.action);
  final FutureOr<void> Function(Emit<String> emit) action;
}

/// Tloc over text sources whose derivation is supplied by the test.
class TextTloc extends Tloc<RunEvent, String> {
  TextTloc(this.accessors, {this.derive = joinLoaded}) : super('init');

  final List<Accessor<String, ()>> accessors;
  final Derive derive;
  final errors = <Object>[];

  late final List<Watched<String>> watched = [
    for (final accessor in accessors) watch(accessor),
  ];

  @override
  List<Watched<Object?>> get sources => watched;

  @override
  FutureOr<MatchResult> matchSources(Emit<String> emit) =>
      derive(watched, emit);

  @override
  void onAnyLoading(Emit<String> emit) => emit('loading');

  @override
  void onAnyError(Object error, StackTrace? stackTrace, Emit<String> emit) =>
      _emitError(error, emit);

  @override
  void handlers() {
    on<RunEvent>((event, emit) => event.action(emit.call));
  }

  @override
  void onError(Object error, StackTrace stackTrace) {
    errors.add(error);
    super.onError(error, stackTrace);
  }
}

void _emitError(Object error, Emit<String> emit) => emit('error: $error');
