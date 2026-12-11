import 'package:uuid/uuid.dart';

import 'planning.dart';
import 'todo.dart';

void validateTodayInterval(int? start, int? end) {
  if (start == null && end == null) return;
  if (start == null || end == null || start < 0 || end <= start || end > 1440) {
    throw const FormatException('Choose a start time before the end time.');
  }
}

class TodayItem {
  final String id, planDate, createdAt, updatedAt;
  final String? todoTaskId, text, completedAt, removedAt;
  final int position;
  final int? startMinute, endMinute;
  final ScheduleColour colour;

  const TodayItem({
    required this.id,
    required this.planDate,
    required this.position,
    required this.createdAt,
    required this.updatedAt,
    this.todoTaskId,
    this.text,
    this.completedAt,
    this.removedAt,
    this.startMinute,
    this.endMinute,
    this.colour = ScheduleColour.black,
  });

  factory TodayItem.fromMap(Map<String, Object?> row) => TodayItem(
    id: row['id'] as String,
    planDate: row['plan_date'] as String,
    position: row['position'] as int,
    createdAt: row['created_at'] as String,
    updatedAt: row['updated_at'] as String,
    todoTaskId: row['todo_task_id'] as String?,
    text: row['text'] as String?,
    completedAt: row['completed_at'] as String?,
    removedAt: row['removed_at'] as String?,
    startMinute: row['start_minute'] as int?,
    endMinute: row['end_minute'] as int?,
    colour: ScheduleColour.parse(row['colour']),
  );

  void validate() {
    LocalDate.parse(planDate);
    validateTodayInterval(startMinute, endMinute);
    final source = todoTaskId;
    if (!Uuid.isValidUUID(fromString: id) ||
        (source != null && !Uuid.isValidUUID(fromString: source)) ||
        position < 0) {
      throw const FormatException('Invalid Today identity or position.');
    }
    if (source == null
        ? text == null || todoText(text!) != text
        : text != null || completedAt != null) {
      throw const FormatException('Invalid Today task text or completion.');
    }
    for (final stamp in [createdAt, updatedAt, completedAt, removedAt]) {
      if (stamp != null && DateTime.tryParse(stamp) == null) {
        throw const FormatException('Invalid Today timestamp.');
      }
    }
  }

  Map<String, Object?> toMap() => {
    'id': id,
    'plan_date': planDate,
    'todo_task_id': todoTaskId,
    'text': text,
    'position': position,
    'start_minute': startMinute,
    'end_minute': endMinute,
    'colour': colour.name,
    'completed_at': completedAt,
    'removed_at': removedAt,
    'created_at': createdAt,
    'updated_at': updatedAt,
  };
}

class TodayTask {
  final TodayItem item;
  final TodoTask? source;
  const TodayTask(this.item, this.source);

  String get title => source?.text ?? item.text!;
  bool get completed => (source?.completedAt ?? item.completedAt) != null;
}
