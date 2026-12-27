/// An interface for components whose data can be deleted, e.g. on logout.
///
/// Unlike `Invalidatable.invalidate`, which asks for newer data, [clear] never
/// loads anything again.
abstract interface class Clearable {
  /// Deletes all data without loading it again.
  void clear();
}
