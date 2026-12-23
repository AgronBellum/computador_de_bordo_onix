import 'package:url_launcher/url_launcher.dart';

import '../models/offline_map.dart';

enum NavigationChoice {
  inApp,
  googleMaps,
  waze,
}

class NavigationLauncher {
  const NavigationLauncher._();

  static Future<bool> openExternal(
    NavigationChoice choice,
    MapDestination destination,
  ) {
    final coordinates = '${destination.position.dy.toStringAsFixed(6)},'
        '${destination.position.dx.toStringAsFixed(6)}';
    final uri = switch (choice) {
      NavigationChoice.googleMaps => Uri.https(
          'www.google.com',
          '/maps/dir/',
          {
            'api': '1',
            'destination': coordinates,
            'travelmode': 'driving',
          },
        ),
      NavigationChoice.waze => Uri.https(
          'www.waze.com',
          '/ul',
          {
            'll': coordinates,
            'navigate': 'yes',
          },
        ),
      NavigationChoice.inApp => null,
    };

    if (uri == null) return Future<bool>.value(false);
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}
