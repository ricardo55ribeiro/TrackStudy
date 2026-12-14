import 'dart:convert';

import 'package:uuid/uuid.dart';

import 'planning.dart';
import 'todo.dart';

void validateTodayInterval(int? start, int? end) {
  if (start == null && end == null) return;
  if (start == null || end == null || start < 0 || end <= start || end > 1440) {
    throw const FormatException('Choose a start time before the end time.');
  }
}

String nextPlanDate(String date) {
  final day = LocalDate.parse(date);
  return LocalDate.key(DateTime(day.year, day.month, day.day + 1));
}

String todayOccurrenceId(String logicalId, String date) =>
    const Uuid().v5(Namespace.url.value, 'trackstudy:today:$logicalId:$date');

Map<String, dynamic> todayJsonObject(Object? value) =>
    Map<String, dynamic>.from(
      (value is String ? jsonDecode(value) : value) as Map? ?? const {},
    );

class TodayDecision {
  final int version;
  final String writer, editedDate, stamp;
  final bool? completed;

  const TodayDecision(
    this.version,
    this.writer,
    this.editedDate,
    this.stamp,
    this.completed,
  );

  factory TodayDecision.parse(Object raw, String planDate) {
    final value = raw is String ? jsonDecode(raw) : raw;
    if (value is! List ||
        value.length != 5 ||
        value[0] is! int ||
        (value[0] as int) < 1 ||
        (value[0] as int) > 9007199254740991 ||
        value[1] is! String ||
        (value[1] as String).isEmpty ||
        (value[1] as String).length > 64 ||
        value[2] is! String ||
        (value[2] as String).compareTo(planDate) < 0 ||
        value[3] is! String ||
        DateTime.tryParse(value[3] as String) == null ||
        (value[4] != null && value[4] is! bool)) {
      throw const FormatException('Invalid Today completion decision.');
    }
    LocalDate.parse(value[2] as String);
    return TodayDecision(value[0], value[1], value[2], value[3], value[4]);
  }

  List<Object?> toJson() => [version, writer, editedDate, stamp, completed];

  int compareTo(TodayDecision other) {
    final order = version.compareTo(other.version);
    return order == 0 ? writer.compareTo(other.writer) : order;
  }

  static Map<String, TodayDecision> log(Object? raw) => {
    for (final entry in todayJsonObject(raw).entries)
      entry.key: TodayDecision.parse(entry.value as Object, entry.key),
  }..keys.forEach(LocalDate.parse);
}

TodayDecision? latestTodayDecision(Map<String, TodayDecision> log) {
  String? latest;
  for (final day in log.keys) {
    if (log[day]!.completed != null &&
        (latest == null || day.compareTo(latest) > 0)) {
      latest = day;
    }
  }
  return latest == null ? null : log[latest];
}

class TodayItem {
  final String id, planDate, createdAt, updatedAt;
  final String? todoTaskId, text, completedAt, removedAt;
  final int position;
  final int? startMinute, endMinute;
  final ScheduleColour colour;
  final String? lineage, legacyCompletedAt;
  final TodayDecision? decision;
  final bool manual, carryEnabled;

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
    this.lineage,
    this.legacyCompletedAt,
    this.decision,
    this.manual = true,
    this.carryEnabled = false,
  });

  String get logicalId => todoTaskId ?? lineage ?? id;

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
    lineage: row['lineage'] as String?,
    legacyCompletedAt: row['legacy_completed_at'] as String?,
    decision: row['decision'] == null
        ? null
        : TodayDecision.parse(row['decision']!, row['plan_date'] as String),
    manual: row['manual'] != 0 && row['manual'] != false,
    carryEnabled: row['carry_enabled'] == 1 || row['carry_enabled'] == true,
  );

  void validate() {
    LocalDate.parse(planDate);
    validateTodayInterval(startMinute, endMinute);
    final source = todoTaskId;
    if (!Uuid.isValidUUID(fromString: id) ||
        (source != null && !Uuid.isValidUUID(fromString: source)) ||
        (lineage != null &&
            (source != null ||
                lineage == id ||
                !Uuid.isValidUUID(fromString: lineage!))) ||
        position < 0) {
      throw const FormatException('Invalid Today identity or position.');
    }
    if (source == null
        ? text == null || todoText(text!) != text
        : text != null || completedAt != null || decision != null) {
      throw const FormatException('Invalid Today task text or completion.');
    }
    for (final stamp in [
      createdAt,
      updatedAt,
      completedAt,
      removedAt,
      legacyCompletedAt,
    ]) {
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
    'lineage': lineage,
    'legacy_completed_at': legacyCompletedAt,
    'decision': decision == null ? null : jsonEncode(decision),
    'manual': manual ? 1 : 0,
    'carry_enabled': carryEnabled ? 1 : 0,
  };
}

class TodayTask {
  final TodayItem item;
  final TodoTask? source;
  final String? completedAt;
  const TodayTask(this.item, this.source, {this.completedAt});

  String get title => source?.text ?? item.text!;
  bool get completed => completedAt != null;
}
