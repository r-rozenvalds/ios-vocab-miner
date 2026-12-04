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

  static Future<void> end() async {
    if (!Platform.isIOS) return;
    try {
      await _ch.invokeMethod<void>('endBackgroundTask');
    } catch (e) {
      log('background task: $e');
    }
  }
}
