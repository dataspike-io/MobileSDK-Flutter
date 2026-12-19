import 'package:flutter/widgets.dart';

import 'package:dataspikemobilesdk/analytics/analytics.dart';

/// Reports [screen] when its route is shown and when the user returns to it.
/// The SDK lives on the host app's navigator, so no NavigatorObserver is used.
class TrackScreen extends StatefulWidget {
  const TrackScreen({super.key, required this.screen, required this.child});

  /// Read on every report: one route can hold several screens.
  final ValueGetter<AnalyticsScreen> screen;
  final Widget child;

  @override
  State<TrackScreen> createState() => _TrackScreenState();
}

class _TrackScreenState extends State<TrackScreen> {
  bool _shown = false;
  bool _wasCurrent = false;

  @override
  void initState() {
    super.initState();
    Analytics.instance.screenMounted();
  }

  @override
  void dispose() {
    Analytics.instance.screenUnmounted();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    if (isCurrent && !_wasCurrent) {
      if (_shown) {
        Analytics.instance.restoreScreen(widget.screen());
      } else {
        _shown = true;
        Analytics.instance.screen(widget.screen());
      }
    }
    _wasCurrent = isCurrent;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
