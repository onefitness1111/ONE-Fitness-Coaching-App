import "../../data/models/client_info.dart";

/// PostgREST returns at most this many rows unless the caller pages.
const packageEntryPageSize = 1000;

/// How many client ids to put in one assignment read.
const packageEntryClientBatch = 40;

/// True when a page came back full, so another page may still exist.
bool packageEntryPageIsFull(int rowCount, {int pageSize = packageEntryPageSize}) =>
    rowCount >= pageSize;

/// A load that stopped early, or that saw a row without a booking or key,
/// is partial. A missing table is absent. Any other error is failed.
PackageEntryLoad packageEntryLoadState({
  required bool absent,
  required bool failed,
  required bool partial,
}) {
  if (absent) return PackageEntryLoad.absent;
  if (failed) return PackageEntryLoad.failed;
  if (partial) return PackageEntryLoad.partial;
  return PackageEntryLoad.loaded;
}

/// Package counts are safe to show only before the assignment table exists,
/// or after a complete load. A failed or partial read is not a zero balance.
bool packageCountsReady(ClientInfo info) =>
    info.packageEntryLoad == PackageEntryLoad.absent ||
    info.packageEntryLoad == PackageEntryLoad.loaded;

/// Keep the last complete assignment read when a later read fails or stops
/// early. With no earlier complete read, the caller shows the load error.
ClientInfo keepLastGoodPackageEntries(ClientInfo previous, ClientInfo next) {
  if (previous.id != next.id) return next;
  final nextBad = next.packageEntryLoad == PackageEntryLoad.failed ||
      next.packageEntryLoad == PackageEntryLoad.partial;
  if (!nextBad) return next;
  if (previous.packageEntryLoad == PackageEntryLoad.loaded) {
    return next.copyWith(
      packageEntryByBooking: previous.packageEntryByBooking,
      packageEntryLoad: PackageEntryLoad.loaded,
    );
  }
  return next;
}

/// Local dismiss keeps a notice unless plan, start, kind, and entry key
/// all match the one that was closed.
bool noticeSurvivesDismiss({
  required String planId,
  required String enrollmentStart,
  required String kind,
  required String entryKey,
  required String dismissedPlanId,
  required String dismissedStart,
  required String dismissedKind,
  required String dismissedEntryKey,
}) =>
    entryKey != dismissedEntryKey ||
    kind != dismissedKind ||
    planId != dismissedPlanId ||
    enrollmentStart != dismissedStart;
