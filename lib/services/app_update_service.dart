import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.version,
    required this.tag,
    required this.downloadUrl,
    required this.releaseUrl,
    this.notes = '',
  });

  final String version;
  final String tag;
  final String downloadUrl;
  final String releaseUrl;
  final String notes;
}

class AppUpdateService {
  AppUpdateService._();

  static final AppUpdateService instance = AppUpdateService._();

  static const _latestReleaseUrl =
      'https://api.github.com/repos/AgronBellum/computador_de_bordo_onix/releases/latest';
  static const _nativeChannel = MethodChannel('onyx_gps/app_update');
  static const _dismissedVersionKey = 'app_update_dismissed_version';

  Future<AppUpdateInfo?> checkForUpdate() async {
    try {
      final package = await PackageInfo.fromPlatform();
      final response = await http.get(
        Uri.parse(_latestReleaseUrl),
        headers: const {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'Onix-PC-de-Bordo',
        },
      ).timeout(const Duration(seconds: 8));

      if (response.statusCode != 200) return null;
      final release = jsonDecode(response.body) as Map<String, dynamic>;
      final tag = (release['tag_name'] as String? ?? '').trim();
      final remoteVersion = _normalizeVersion(tag);
      if (remoteVersion.isEmpty ||
          !_isNewer(remoteVersion, _normalizeVersion(package.version))) {
        return null;
      }

      // Não repita o mesmo aviso a cada abertura do app. Uma versão nova
      // continuará liberando o aviso normalmente.
      final preferences = await SharedPreferences.getInstance();
      if (preferences.getString(_dismissedVersionKey) == remoteVersion) {
        return null;
      }

      final assets = (release['assets'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>();
      final apkAssets = assets.where((asset) {
        return (asset['name'] as String? ?? '').toLowerCase().endsWith('.apk');
      }).toList(growable: false);
      final abis = await _supportedAbis();
      final apk = _selectApk(apkAssets, abis);
      final downloadUrl = apk['browser_download_url'] as String?;
      if (downloadUrl == null || downloadUrl.isEmpty) return null;

      return AppUpdateInfo(
        version: remoteVersion,
        tag: tag,
        downloadUrl: downloadUrl,
        releaseUrl: release['html_url'] as String? ?? downloadUrl,
        notes: (release['body'] as String? ?? '').trim(),
      );
    } catch (_) {
      // A falha de internet nunca deve atrapalhar o uso do computador de bordo.
      return null;
    }
  }

  Future<void> rememberDismissed(AppUpdateInfo update) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_dismissedVersionKey, update.version);
  }

  Future<List<String>> _supportedAbis() async {
    try {
      final result = await _nativeChannel.invokeMethod<List<dynamic>>(
        'getSupportedAbis',
      );
      return (result ?? const [])
          .whereType<String>()
          .map((abi) => abi.toLowerCase())
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Map<String, dynamic> _selectApk(
    List<Map<String, dynamic>> assets,
    List<String> abis,
  ) {
    for (final abi in abis) {
      for (final asset in assets) {
        final name = (asset['name'] as String? ?? '').toLowerCase();
        if (name.contains(abi)) return asset;
      }
    }
    // Fallback para versões antigas do Release que ainda tenham apenas um APK.
    return assets.isEmpty ? <String, dynamic>{} : assets.first;
  }

  Future<void> downloadAndInstall(AppUpdateInfo update) async {
    final response = await http.get(Uri.parse(update.downloadUrl)).timeout(
          const Duration(minutes: 5),
        );
    if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
      throw const HttpException('Não foi possível baixar a atualização.');
    }

    final directory = await getTemporaryDirectory();
    final apk = File('${directory.path}/onix-pc-bordo-${update.version}.apk');
    await apk.writeAsBytes(response.bodyBytes, flush: true);
    await _nativeChannel.invokeMethod<void>('installApk', {'path': apk.path});
  }

  String _normalizeVersion(String value) {
    final match = RegExp(r'(\d+(?:\.\d+){0,3})').firstMatch(value);
    return match?.group(1) ?? '';
  }

  bool _isNewer(String remote, String current) {
    final remoteParts = remote.split('.').map(int.parse).toList();
    final currentParts =
        (current.isEmpty ? '0' : current).split('.').map(int.parse).toList();
    final length = remoteParts.length > currentParts.length
        ? remoteParts.length
        : currentParts.length;
    for (var index = 0; index < length; index++) {
      final remotePart = index < remoteParts.length ? remoteParts[index] : 0;
      final currentPart = index < currentParts.length ? currentParts[index] : 0;
      if (remotePart != currentPart) return remotePart > currentPart;
    }
    return false;
  }
}
