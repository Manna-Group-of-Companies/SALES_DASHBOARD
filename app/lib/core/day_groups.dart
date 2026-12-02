// Orders under the day they were placed. The GM asked on 2 Dec 2026 to see
// the Follow-up list "datewise". How a phone lays a list out is its own
// business: the dashboard's Follow-up is a table with its own date column,
// and no rule about money, approval or stock depends on this.

/// One day's rows. [day] is `yyyy-mm-dd`, or '' for rows with no date.
class DayGroup<T> {
  final String day;
  final List<T> items;
  const DayGroup(this.day, this.items);
}

/// [items] under their day, newest day first; within a day, the order they
/// came in. A row with no readable date is not dropped (it would vanish from
/// the GM's list without a word) but goes last, under day ''.
List<DayGroup<T>> groupByDay<T>(
    Iterable<T> items, dynamic Function(T) dayOf) {
  final byDay = <String, List<T>>{};
  for (final x in items) {
    (byDay[isoDay(dayOf(x))] ??= <T>[]).add(x);
  }
  final days = byDay.keys.toList()
    ..sort((a, b) {
      if (a.isEmpty || b.isEmpty) return a.isEmpty ? (b.isEmpty ? 0 : 1) : -1;
      return b.compareTo(a);
    });
  return [for (final d in days) DayGroup<T>(d, byDay[d]!)];
}

/// The `yyyy-mm-dd` a value starts with, or ''. Frappe sends a date as
/// '2026-12-02', a datetime as '2026-12-02 10:15:00', and an unset one as
/// null, '' or 'null'.
String isoDay(dynamic raw) {
  final m = RegExp(r'^\d{4}-\d{2}-\d{2}').firstMatch('${raw ?? ''}'.trim());
  if (m == null) return '';
  return DateTime.tryParse(m.group(0)!) == null ? '' : m.group(0)!;
}

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// A day's heading: Today, Yesterday, otherwise "Mon, 30 Nov 2026". [today]
/// is the server's day, as every date rule in the app reads it. The year
/// stays, because the list runs back across New Year.
String dayHeading(String day, DateTime today) {
  if (day.isEmpty) return 'Date not known';
  final d = DateTime.tryParse(day);
  if (d == null) return day;
  // In UTC, so a clock change can never make a day 23 hours long.
  final gap = DateTime.utc(today.year, today.month, today.day)
      .difference(DateTime.utc(d.year, d.month, d.day))
      .inDays;
  if (gap == 0) return 'Today';
  if (gap == 1) return 'Yesterday';
  return '${_weekdays[d.weekday - 1]}, ${d.day} ${_months[d.month - 1]} ${d.year}';
}
