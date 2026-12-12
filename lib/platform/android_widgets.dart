import 'dart:async';
import 'dart:io';

import 'package:jni/jni.dart';
import 'package:jni_flutter/jni_flutter.dart';

import '../data/local_repository.dart';

// This uses the JNI plugin already registered in both Flutter engines
void refreshAndroidWidgets() {
  if (!Platform.isAndroid) return;
  try {
    final receiver = JClass.forName('dev/trackstudy/trackstudy/WidgetEvents');
    try {
      final context = androidApplicationContext;
      try {
        receiver
            .staticMethodId('dataChanged', '(Landroid/content/Context;)Z')
            .call(receiver, jboolean.type, [context]);
      } finally {
        context.release();
      }
    } finally {
      receiver.release();
    }
  } catch (_) {
    // Widget delivery has its own refresh timer and must never fail a write
  }
}

class AndroidWidgetWrites {
  final LocalStudyRepository repository;
  String? _theme;
  AndroidWidgetWrites(this.repository) {
    try {
      _theme = repository.preference('theme', 'system');
    } catch (_) {
      // The repository owns startup and database errors
    }
  }

  static const _planningTables = {
    'schedule_blocks',
    'academic_events',
    'today_items',
    'todo_tasks',
    'todo_topics',
  };

  void run(void Function() operation) {
    var changed = false;
    var preferences = false;
    final updates = repository.db.updatesSync.listen((update) {
      changed |= _planningTables.contains(update.tableName);
      preferences |= update.tableName == 'preferences';
    });
    try {
      operation();
    } finally {
      unawaited(updates.cancel());
    }
    if (preferences) {
      try {
        final theme = repository.preference('theme', 'system');
        changed |= _theme != theme;
        _theme = theme;
      } catch (_) {
        changed = true;
      }
    }
    if (changed) refreshAndroidWidgets();
  }
}
