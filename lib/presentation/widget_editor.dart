import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'monthly.dart';
import 'schedule.dart';

const _channel = MethodChannel('dev.trackstudy/widget_editor');
Future<void> closeWidgetEditor() => _channel.invokeMethod<void>('close');

class WidgetEditor extends StatefulWidget {
  final DateTime date;
  final bool event;
  const WidgetEditor({super.key, required this.date, required this.event});

  @override
  State<WidgetEditor> createState() => _WidgetEditorState();
}

class _WidgetEditorState extends State<WidgetEditor> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => widget.event
            ? AcademicEditor(date: widget.date)
            : ScheduleEditor(weekday: widget.date.weekday),
      );
      if (mounted) await closeWidgetEditor();
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold();
}
