import '../scan/scan_job_api.dart';
import 'models/my_plant.dart';

/// "Re-scan of {plant name}" for a scan started from a My Plants plant, or
/// null when [job] names no plant or the mirror has no such plant (the
/// caller then shows the normal label).
String? rescanLabelFor(ScanJob job, Iterable<MyPlant> plants) {
  final uuid = job.plantUuid;
  if (uuid == null) return null;
  for (final p in plants) {
    if (p.uuid == uuid) return 'Re-scan of ${p.commonName}';
  }
  return null;
}
