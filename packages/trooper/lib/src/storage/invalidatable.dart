/// An interface for components that manage cached or derived resources
/// and can be invalidated.
///
/// Implemented by cache stores, query accessors, controllers, and mutation triggers
/// to say that their data is out of date. What is in use loads again. To delete
/// data instead, see `Clearable`.
///
/// ### Example:
/// ```dart
/// class MyCache implements Invalidatable {
///   @override
///   void invalidate() {
///     // Mark all entries as stale
///   }
/// }
/// ```
abstract interface class Invalidatable {
  /// Marks the data as out of date, so that it is loaded again when needed.
  void invalidate();
}
