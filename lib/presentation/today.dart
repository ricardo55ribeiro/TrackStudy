import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../application/study_controller.dart';
import '../domain/planning.dart';
import '../domain/today.dart';
import '../domain/todo.dart';
import 'common.dart';
import 'planning_colours.dart';

class TodayScreen extends ConsumerWidget {
  final bool showHeading;
  const TodayScreen({super.key, this.showHeading = true});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final study = ref.watch(studyProvider);
    final date = study.todayDate;
    final tasks = study.repository.todayTasks(date);
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: pageInset(context, desktop: 28),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showHeading) Text('Today', style: theme.textTheme.headlineSmall),
          Row(
            children: [
              Expanded(
                child: Text(
                  DateFormat(
                    'EEEE, d MMMM',
                    'en_US',
                  ).format(LocalDate.parse(date)),
                  style: theme.textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: 'Add to Today',
                icon: const Icon(Icons.add),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => _AddTodayDialog(date: date),
                ),
              ),
            ],
          ),
          if (tasks.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('Add tasks for today using +'),
            )
          else
            Expanded(
              child: ListView.separated(
                key: ValueKey(date),
                itemCount: tasks.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final task = tasks[index];
                  return _TodayRow(
                    key: ValueKey(task.item.id),
                    task: task,
                    onCompleted: (checked) =>
                        study.setTodayCompleted(task, checked),
                    onEdit: () =>
                        openTodayEditor(context, task, expectedDate: date),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _TodayRow extends StatelessWidget {
  final TodayTask task;
  final ValueChanged<bool> onCompleted;
  final VoidCallback onEdit;
  const _TodayRow({
    super.key,
    required this.task,
    required this.onCompleted,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final item = task.item;
    final scheme = Theme.of(context).colorScheme;
    final title = Text(
      task.title,
      style: TextStyle(
        color: task.completed ? scheme.onSurfaceVariant : scheme.onSurface,
        decoration: task.completed ? TextDecoration.lineThrough : null,
      ),
    );
    final time = item.startMinute == null
        ? const Icon(Icons.access_time, size: 19, semanticLabel: 'Set time')
        : Text(
            '${WallTime.label(item.startMinute!)} - ${WallTime.label(item.endMinute!)}',
            style: Theme.of(context).textTheme.bodySmall,
          );
    return Row(
      children: [
        SizedBox.square(
          dimension: 48,
          child: Checkbox(
            key: ValueKey('today-check-${item.id}'),
            semanticLabel:
                '${task.completed ? 'Restore' : 'Complete'} ${task.title}',
            value: task.completed,
            onChanged: (value) => onCompleted(value!),
          ),
        ),
        Expanded(
          child: InkWell(
            onTap: onEdit,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                child: LayoutBuilder(
                  builder: (context, box) {
                    final narrow =
                        item.startMinute != null &&
                        box.maxWidth <
                            MediaQuery.textScalerOf(context).scale(270);
                    if (narrow) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [title, const SizedBox(height: 4), time],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: title),
                        const SizedBox(width: 8),
                        time,
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _AddTodayDialog extends ConsumerStatefulWidget {
  final String date;
  const _AddTodayDialog({required this.date});

  @override
  ConsumerState<_AddTodayDialog> createState() => _AddTodayDialogState();
}

class _AddTodayDialogState extends ConsumerState<_AddTodayDialog> {
  final selected = <String>{};
  final title = TextEditingController();
  bool standalone = false;
  String query = '';
  String? error;

  @override
  void dispose() {
    title.dispose();
    super.dispose();
  }

  void save() {
    final study = ref.read(studyProvider);
    String? newTitle;
    try {
      study.requireCurrentDate(widget.date);
      if (standalone) newTitle = todoText(title.text);
    } on FormatException catch (failure) {
      setState(() => error = failure.message);
      return;
    }
    if (study.perform(() {
      if (newTitle != null) {
        study.repository.addTodayTask(widget.date, newTitle);
      } else if (study.repository.addTodayFromTodo(widget.date, selected) ==
          0) {
        throw const FormatException(
          'The selected tasks are no longer available.',
        );
      }
    })) {
      Navigator.pop(context);
    } else {
      setState(() => error = study.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final study = ref.watch(studyProvider);
    final repository = study.repository;
    final linked = standalone
        ? const <String?>{}
        : repository
              .todayTasks(widget.date)
              .map((t) => t.item.todoTaskId)
              .toSet();
    final eligible = [
      if (!standalone)
        for (final topic in repository.todoTopics())
          for (final task in repository.todoTasks(topic.id))
            if (!task.completed && !linked.contains(task.id))
              (task: task, topic: topic.title),
    ];
    final counts = <String, int>{};
    for (final entry in eligible) {
      counts.update(entry.task.text, (n) => n + 1, ifAbsent: () => 1);
    }
    final stale = widget.date != study.todayDate;
    return AlertDialog(
      title: Text(standalone ? 'New task for today only' : 'Add to Today'),
      content: SizedBox(
        width: 420,
        child: ListView(
          shrinkWrap: true,
          children: [
            if (standalone)
              TextField(
                controller: title,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Task name'),
                textInputAction: TextInputAction.done,
                onSubmitted: (_) {
                  if (!stale) save();
                },
              )
            else ...[
              const Text('Add from To-Do List'),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: stale
                      ? null
                      : () => setState(() {
                          standalone = true;
                          error = null;
                        }),
                  child: const Text('New task for today only'),
                ),
              ),
              if (eligible.length >= 10)
                TextField(
                  decoration: const InputDecoration(labelText: 'Search tasks'),
                  onChanged: (value) =>
                      setState(() => query = value.trim().toLowerCase()),
                ),
              if (eligible.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('No available tasks.'),
                ),
              for (final entry in eligible)
                if (entry.task.text.toLowerCase().contains(query) ||
                    eligible.length < 10)
                  CheckboxListTile(
                    key: ValueKey('today-select-${entry.task.id}'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: selected.contains(entry.task.id),
                    title: Text(entry.task.text),
                    subtitle: counts[entry.task.text] == 1
                        ? null
                        : Text(entry.topic),
                    onChanged: (value) => setState(() {
                      if (value == true) {
                        selected.add(entry.task.id);
                      } else {
                        selected.remove(entry.task.id);
                      }
                    }),
                  ),
            ],
            if (stale || error != null)
              _TodayError(
                stale ? 'The date changed. Reopen this dialog.' : error!,
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed:
              stale ||
                  (!standalone &&
                      !eligible.any((e) => selected.contains(e.task.id)))
              ? null
              : save,
          child: const Text('Add'),
        ),
      ],
    );
  }
}

Future<void> openTodayEditor(
  BuildContext context,
  TodayTask task, {
  required String expectedDate,
}) => showDialog<void>(
  context: context,
  builder: (_) => _TodayEditor(task: task, expectedDate: expectedDate),
);

class _TodayEditor extends ConsumerStatefulWidget {
  final TodayTask task;
  final String expectedDate;
  const _TodayEditor({required this.task, required this.expectedDate});

  @override
  ConsumerState<_TodayEditor> createState() => _TodayEditorState();
}

class _TodayEditorState extends ConsumerState<_TodayEditor> {
  late final item = widget.task.item;
  late final title = TextEditingController(text: item.text);
  late final start = TextEditingController(
    text: item.startMinute == null ? '' : WallTime.label(item.startMinute!),
  );
  late final end = TextEditingController(
    text: item.endMinute == null ? '' : WallTime.label(item.endMinute!),
  );
  late var colour = item.colour;
  String? error;

  @override
  void dispose() {
    title.dispose();
    start.dispose();
    end.dispose();
    super.dispose();
  }

  void commit(void Function(StudyController) change) {
    final study = ref.read(studyProvider);
    try {
      study.requireCurrentDate(widget.expectedDate);
    } on FormatException catch (failure) {
      setState(() => error = failure.message);
      return;
    }
    if (study.perform(() => change(study))) {
      Navigator.pop(context);
    } else {
      setState(() => error = study.error);
    }
  }

  void save({bool clear = false}) {
    try {
      final startMinute = clear ? null : WallTime.parse(start.text);
      final endMinute = clear ? null : WallTime.parse(end.text);
      validateTodayInterval(startMinute, endMinute);
      final name = item.todoTaskId == null ? todoText(title.text) : null;
      commit((study) {
        study.repository.saveTodayTime(
          item.id,
          item.planDate,
          startMinute,
          endMinute,
          colour,
          text: name,
        );
      });
    } on FormatException catch (failure) {
      setState(() => error = failure.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final study = ref.watch(studyProvider);
    final current = study.repository
        .todayTasks(item.planDate)
        .where((task) => task.item.id == item.id)
        .firstOrNull;
    final stale = widget.expectedDate != study.todayDate;
    final enabled = !stale && current != null;
    final standalone = item.todoTaskId == null;
    return AlertDialog(
      scrollable: true,
      title: Text(
        standalone ? 'Today task' : current?.title ?? widget.task.title,
      ),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (standalone)
              TextField(
                controller: title,
                decoration: const InputDecoration(labelText: 'Task name'),
                onChanged: (_) => setState(() {}),
              ),
            Row(
              children: [
                for (final (label, controller) in [
                  ('Start time', start),
                  ('End time', end),
                ]) ...[
                  if (controller == end) const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: controller,
                      keyboardType: TextInputType.datetime,
                      decoration: InputDecoration(
                        labelText: label,
                        hintText: 'HH:MM',
                      ),
                    ),
                  ),
                ],
              ],
            ),
            PlanningColourSelector(
              colour: colour,
              onChanged: (value) => setState(() => colour = value),
              keyPrefix: 'today',
            ),
            if (stale || current == null || error != null)
              _TodayError(
                stale
                    ? 'The date changed. Reopen this dialog.'
                    : current == null
                    ? 'This Today item is no longer available.'
                    : error!,
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: !enabled
              ? null
              : () => commit((study) {
                  study.repository.removeTodayTask(item.id, item.planDate);
                }),
          child: const Text('Remove from Today'),
        ),
        if (current?.item.startMinute != null)
          TextButton(
            onPressed: enabled ? () => save(clear: true) : null,
            child: const Text('Clear time'),
          ),
        if (standalone &&
            current?.item.startMinute == null &&
            title.text != current?.title)
          TextButton(
            onPressed: enabled ? () => save(clear: true) : null,
            child: const Text('Save name'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: enabled ? save : null,
          child: const Text('Save time'),
        ),
      ],
    );
  }
}

class _TodayError extends StatelessWidget {
  final String message;
  const _TodayError(this.message);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text(
      message,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  );
}
