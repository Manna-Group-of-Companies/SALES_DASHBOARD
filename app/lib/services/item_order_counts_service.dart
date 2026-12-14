// Reads how often each item has been ordered, for the search boxes to list
// the most ordered first (14 Dec 2026; see core/product_search.dart).
//
// A GET, so it is kept on the phone like every read (net_cache) and a dead
// zone still ranks by the last counts read. A failure is not an error: the
// search keeps the catalogue's order, which is how it was before.

import 'package:manna_field_sales/core/product_search.dart';
import 'package:manna_field_sales/core/session.dart';

abstract final class ItemOrderCountsService {
  static Future<void>? _loading;

  /// Reads the counts once per app run; later calls wait on the same read.
  static Future<void> load() => _loading ??= _read();

  static Future<void> _read() async {
    try {
      final r = await Session.I.dio.get('/api/method/manna_item_order_counts');
      final m = r.data is Map ? r.data['message'] : null;
      final counts = m is Map ? m['counts'] : null;
      if (counts is Map) {
        ItemOrderCounts.set({
          for (final e in counts.entries)
            '${e.key}': e.value is num ? (e.value as num).toInt() : int.tryParse('${e.value}') ?? 0,
        });
      } else {
        _loading = null; // tried again next time
      }
    } catch (_) {
      _loading = null;
    }
  }
}
