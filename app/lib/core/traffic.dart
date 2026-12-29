import 'models.dart';

String dayKey(DateTime date) {
  final local = date.toLocal();
  final y = local.year.toString().padLeft(4, '0');
  final m = local.month.toString().padLeft(2, '0');
  final d = local.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

class TrafficSummary {
  const TrafficSummary({
    required this.today,
    required this.last7Days,
    required this.weekUpBytes,
    required this.weekDownBytes,
    required this.totalUpBytes,
    required this.totalDownBytes,
  });

  final UsageDay today;
  final List<UsageDay> last7Days;
  final int weekUpBytes;
  final int weekDownBytes;
  final int totalUpBytes;
  final int totalDownBytes;

  int get weekTotalBytes => weekUpBytes + weekDownBytes;
  int get totalBytes => totalUpBytes + totalDownBytes;
}

TrafficSummary aggregateTraffic(
  List<UsageDay> rows, {
  required DateTime now,
  int sessionUpBytes = 0,
  int sessionDownBytes = 0,
}) {
  final byDay = <String, UsageDay>{};
  var totalUp = sessionUpBytes;
  var totalDown = sessionDownBytes;
  for (final row in rows) {
    final existing = byDay[row.day];
    byDay[row.day] = existing == null
        ? row
        : existing.plus(row.upBytes, row.downBytes);
    totalUp += row.upBytes;
    totalDown += row.downBytes;
  }

  final todayDate = DateTime(now.year, now.month, now.day);
  final last7 = <UsageDay>[];
  var weekUp = 0;
  var weekDown = 0;
  for (var offset = 6; offset >= 0; offset--) {
    final date = todayDate.subtract(Duration(days: offset));
    final key = dayKey(date);
    var entry = byDay[key] ?? UsageDay(day: key, upBytes: 0, downBytes: 0);
    if (offset == 0) {
      entry = entry.plus(sessionUpBytes, sessionDownBytes);
    }
    last7.add(entry);
    weekUp += entry.upBytes;
    weekDown += entry.downBytes;
  }

  return TrafficSummary(
    today: last7.last,
    last7Days: last7,
    weekUpBytes: weekUp,
    weekDownBytes: weekDown,
    totalUpBytes: totalUp,
    totalDownBytes: totalDown,
  );
}

String formatBytes(num bytes) {
  if (bytes < 1024) return '${bytes.toInt()} B';
  const units = <String>['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = units.first;
  for (final u in units) {
    unit = u;
    if (value < 1024) break;
    value /= 1024;
  }
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} $unit';
}

String formatBps(num bps) => '${formatBytes(bps)}/s';

String formatDuration(Duration duration) {
  final h = duration.inHours.toString().padLeft(2, '0');
  final m = (duration.inMinutes % 60).toString().padLeft(2, '0');
  final s = (duration.inSeconds % 60).toString().padLeft(2, '0');
  return '$h:$m:$s';
}
