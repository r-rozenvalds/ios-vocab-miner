// Background time from iOS (KagayakuBackground in AppDelegate.swift): keeps the media server answering while
// AnkiMobile downloads a card's media.
import 'dart:io';

import 'package:flutter/services.dart';

import '../spike/log.dart';

class BackgroundTask {
  static const _ch = MethodChannel('kagayaku/app');

  static Future<void> begin() async {
    if (!Platform.isIOS) return;
    try {
      final ok = await _ch.invokeMethod<bool>('beginBackgroundTask');
      if (ok != true) log('background task refused by iOS');
    } catch (e) {
      log('background task: $e');
    }
  }

  /// Keeps a folder (and what's in it) out of the iCloud / computer backup.
  static Future<void> excludeFromBackup(String path) async {
    if (!Platform.isIOS) return;
    try {
      await _ch.invokeMethod<void>('excludeFromBackup', {'path': path});
    } catch (e) {
      log('exclude from backup: $e');
    }
  }

  /// Makes iOS read the "hide the home bar" preference again; returns what each view controller answered.
  static Future<String?> refreshHomeIndicator() async {
    if (!Platform.isIOS) return null;
    try {
      return await _ch.invokeMethod<String>('refreshHomeIndicator');
    } catch (e) {
      return 'failed: $e';
    }
  }

  static Future<void> end() async {
    if (!Platform.isIOS) return;
    try {
      await _ch.invokeMethod<void>('endBackgroundTask');
    } catch (e) {
      log('background task: $e');
    }
  }
}
