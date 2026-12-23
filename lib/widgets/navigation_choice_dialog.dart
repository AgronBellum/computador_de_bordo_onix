import 'package:flutter/material.dart';

import '../models/offline_map.dart';
import '../services/navigation_launcher.dart';

Future<NavigationChoice?> showNavigationChoiceDialog(
  BuildContext context, {
  required MapDestination destination,
  String? details,
}) {
  return showDialog<NavigationChoice>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Como deseja navegar?'),
      content: Text(
        details == null || details.isEmpty
            ? destination.name
            : '${destination.name}\n\n$details',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('CANCELAR'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(
            dialogContext,
            NavigationChoice.inApp,
          ),
          icon: const Icon(Icons.map_outlined),
          label: const Text('CONTINUAR NO APP'),
        ),
        OutlinedButton.icon(
          onPressed: () => Navigator.pop(
            dialogContext,
            NavigationChoice.googleMaps,
          ),
          icon: const Icon(Icons.map),
          label: const Text('GOOGLE MAPS'),
        ),
        OutlinedButton.icon(
          onPressed: () => Navigator.pop(
            dialogContext,
            NavigationChoice.waze,
          ),
          icon: const Icon(Icons.navigation),
          label: const Text('WAZE'),
        ),
      ],
    ),
  );
}
