// Whether a screen is what the user is looking at (3 Dec 2026). The
// dashboard re-reads its Item Requests count every minute; on the phone that
// read is made only while the count can be seen, since a phone in a pocket
// would otherwise spend data and battery on a badge nobody looks at. Coming
// back to the screen, or to the app, re-reads it anyway.

import 'package:flutter/widgets.dart';

/// True while the app is in front and nothing is opened over [context]'s
/// screen. Anything not yet known counts as seen: a read too many costs one
/// request, a read missed leaves a stale count.
bool onScreen(BuildContext context) {
  final app = WidgetsBinding.instance.lifecycleState;
  return (app == null || app == AppLifecycleState.resumed) &&
      (ModalRoute.isCurrentOf(context) ?? true);
}
