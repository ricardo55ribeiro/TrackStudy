import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../application/study_controller.dart';
import '../domain/planning.dart';
import '../domain/today.dart';
import '../domain/todo.dart';
import 'common.dart';
import 'planning_colours.dart';

const _actionText = TextStyle(fontWeight: FontWeight.bold);
const _newDailyTaskLabel = 'New daily task';
const _datedFieldGap = SizedBox(height: 16);

String _dateLabel(DateTime date, String today) => DateFormat(
  date.year == LocalDate.parse(today).year ? 'EEEE, d MMMM' : 'EEEE, d MMMM y',
  'en_US',
).format(date);

class TodayScreen extends ConsumerStatefulWidget {
  const TodayScreen({super.key});

  @override
  ConsumerState<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends ConsumerState<TodayScreen> {
  DateTime? browsedDate;

  void move(DateTime date, int days, String actualDate) {
    final next = DateTime(date.year, date.month, date.day + days);
    setState(
      () => browsedDate = LocalDate.key(next) == actualDate ? null : next,
    );
  }

  @override
  Widget build(BuildContext context) {
    final study = ref.watch(studyProvider);
    final actualDate = study.todayDate;
    final selected = browsedDate ?? LocalDate.parse(actualDate);
    final date = LocalDate.key(selected);
    final tasks = study.repository.todayTasks(date);
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        pageInset(context, desktop: 28),
        4,
        pageInset(context, desktop: 28),
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Previous day',
                        onPressed: date == '1900-01-01'
                            ? null
                            : () => move(selected, -1, actualDate),
                        icon: const Icon(Icons.chevron_left),
                      ),
                      Flexible(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _dateLabel(selected, actualDate),
                              key: const ValueKey('today-date'),
                              maxLines: 1,
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Next day',
                        onPressed: date == '9999-12-31'
                            ? null
                            : () => move(selected, 1, actualDate),
                        icon: const Icon(Icons.chevron_right),
                      ),
                    ],
                  ),
                ),
              ),
              TextButton(
                key: const ValueKey('today-reset'),
                onPressed: () {
                  study.checkClock();
                  setState(() => browsedDate = null);
                },
                child: const Text('Today', style: _actionText),
              ),
            ],
          ),
          Expanded(
            child: CustomScrollView(
              key: PageStorageKey(date),
              slivers: [
                SliverReorderableList(
                  key: ValueKey((
                    date,
                    tasks.map((task) => task.item.id).join(','),
                  )),
                  itemCount: tasks.length,
                  proxyDecorator: (child, index, animation) => Material(
                    color: theme.colorScheme.surfaceContainer,
                    elevation: 2,
                    borderRadius: BorderRadius.circular(6),
                    child: child,
                  ),
                  onReorderItem: (oldIndex, newIndex) {
                    final expected = [for (final task in tasks) task.item.id];
                    final reordered = [...expected];
                    reordered.insert(newIndex, reordered.removeAt(oldIndex));
                    study.perform(
                      () => study.repository.reorderTodayTasks(
                        date,
                        reordered,
                        expectedOrder: expected,
                      ),
                    );
                  },
                  itemBuilder: (context, index) {
                    final task = tasks[index];
                    return Column(
                      key: ValueKey(task.item.id),
                      children: [
                        _TodayRow(
                          task: task,
                          index: index,
                          onCompleted: date.compareTo(actualDate) > 0
                              ? null
                              : (checked) => study.setTodayCompleted(
                                  task,
                                  checked,
                                  expectedDate: actualDate,
                                ),
                          onEdit: () => openTodayEditor(
                            context,
                            task,
                            expectedDate: actualDate,
                          ),
                        ),
                        if (index < tasks.length - 1) const Divider(height: 1),
                      ],
                    );
                  },
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(top: tasks.isEmpty ? 0 : 2),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Tooltip(
                        message: 'Add to Today',
                        excludeFromSemantics: true,
                        child: SizedBox.square(
                          dimension: 48,
                          child: TextButton(
                            style: TextButton.styleFrom(
                              minimumSize: const Size.square(48),
                              padding: EdgeInsets.zero,
                            ),
                            onPressed: () => showDialog<void>(
                              context: context,
                              builder: (_) => _AddTodayDialog(
                                planDate: date,
                                expectedDate: actualDate,
                              ),
                            ),
                            child: Semantics(
                              label: 'Add to Today',
                              excludeSemantics: true,
                              child: Text(
                                '+',
                                style: _actionText.copyWith(fontSize: 22),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TodayRow extends StatelessWidget {
  final TodayTask task;
  final int index;
  final ValueChanged<bool>? onCompleted;
  final VoidCallback onEdit;
  const _TodayRow({
    required this.task,
    required this.index,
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
    final android = Theme.of(context).platform == TargetPlatform.android;
    final body = InkWell(
      onTap: onEdit,
      mouseCursor: android ? null : SystemMouseCursors.grab,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
          child: LayoutBuilder(
            builder: (context, box) {
              final narrow =
                  item.startMinute != null &&
                  box.maxWidth < MediaQuery.textScalerOf(context).scale(270);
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
            onChanged: onCompleted == null
                ? null
                : (value) => onCompleted!(value!),
          ),
        ),
        Expanded(
          child: android
              ? ReorderableDelayedDragStartListener(index: index, child: body)
              : ReorderableDragStartListener(index: index, child: body),
        ),
      ],
    );
  }
}

class _AddTodayDialog extends ConsumerStatefulWidget {
  final String planDate;
  final String expectedDate;
  const _AddTodayDialog({required this.planDate, required this.expectedDate});

  @override
  ConsumerState<_AddTodayDialog> createState() => _AddTodayDialogState();
}

class _AddTodayDialogState extends ConsumerState<_AddTodayDialog> {
  final selected = <String>{};
  final title = TextEditingController();
  bool standalone = false;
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
      study.requireCurrentDate(widget.expectedDate);
      if (standalone) newTitle = todoText(title.text);
    } on FormatException catch (failure) {
      setState(() => error = failure.message);
      return;
    }
    if (study.perform(() {
      if (newTitle != null) {
        study.repository.addTodayTask(widget.planDate, newTitle);
      } else if (study.repository.addTodayFromTodo(widget.planDate, selected) ==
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
              .todayTasks(widget.planDate)
              .map((t) => t.item.todoTaskId)
              .toSet();
    final groups = <({TodoTopic topic, List<TodoTask> tasks})>[];
    if (!standalone) {
      for (final topic in repository.todoTopics()) {
        final tasks = repository
            .todoTasks(topic.id)
            .where((task) => !task.completed && !linked.contains(task.id))
            .toList();
        if (tasks.isNotEmpty) groups.add((topic: topic, tasks: tasks));
      }
    }
    final stale = widget.expectedDate != study.todayDate;
    return AlertDialog(
      title: Text(standalone ? _newDailyTaskLabel : 'Add to Today'),
      content: SizedBox(
        width: 420,
        child: ListView(
          shrinkWrap: true,
          children: [
            if (widget.planDate != widget.expectedDate) ...[
              Text(
                _dateLabel(
                  LocalDate.parse(widget.planDate),
                  widget.expectedDate,
                ),
              ),
              if (standalone) _datedFieldGap else const SizedBox(height: 4),
            ],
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
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size.square(48),
                    alignment: Alignment.centerLeft,
                  ),
                  onPressed: stale
                      ? null
                      : () => setState(() {
                          standalone = true;
                          error = null;
                        }),
                  child: const Text(_newDailyTaskLabel, style: _actionText),
                ),
              ),
              if (groups.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('No available tasks.'),
                ),
              for (final (index, group) in groups.indexed) ...[
                if (index > 0) const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.only(top: 10, bottom: 2),
                  child: Semantics(
                    header: true,
                    child: Text(
                      group.topic.title,
                      key: ValueKey('today-topic-${group.topic.id}'),
                      style: Theme.of(context).textTheme.titleSmall!.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                for (final task in group.tasks)
                  CheckboxListTile(
                    key: ValueKey('today-select-${task.id}'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: selected.contains(task.id),
                    title: Text(task.text),
                    onChanged: (value) => setState(() {
                      if (value == true) {
                        selected.add(task.id);
                      } else {
                        selected.remove(task.id);
                      }
                    }),
                  ),
              ],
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
                      !groups.any(
                        (group) => group.tasks.any(
                          (task) => selected.contains(task.id),
                        ),
                      ))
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
            if (item.planDate != widget.expectedDate) ...[
              Text(
                _dateLabel(LocalDate.parse(item.planDate), widget.expectedDate),
              ),
              _datedFieldGap,
            ],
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
