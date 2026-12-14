import '../domain/today.dart';
import 'sync_gateway.dart';

const todayFieldColumns = {
  'position': ['position'],
  'interval': ['start_minute', 'end_minute'],
  'colour': ['colour'],
  'text': ['text'],
  'membership': ['removed_at'],
  'legacy': ['completed_at', 'legacy_completed_at'],
};

int _compareStamp(List a, List b) {
  final order = (a[0] as int).compareTo(b[0] as int);
  return order == 0 ? (a[1] as String).compareTo(b[1] as String) : order;
}

bool _manual(SyncRow row) => row['manual'] != false && row['manual'] != 0;
bool _eligible(SyncRow row) =>
    row['carry_enabled'] == true || row['carry_enabled'] == 1;

SyncRow mergeTodayFields(
  SyncRow incoming,
  SyncRow existing,
  bool incomingWins,
) {
  final result = {...(incomingWins ? incoming : existing)};
  final iVersions = todayJsonObject(incoming['field_versions']);
  final eVersions = todayJsonObject(existing['field_versions']);
  final iMembership = iVersions['membership'] as List? ?? [0, ''];
  final eMembership = eVersions['membership'] as List? ?? [0, ''];
  final membershipOrder = _compareStamp(iMembership, eMembership);
  final aRemoved = incoming['removed_at'] != null;
  final bRemoved = existing['removed_at'] != null;
  bool? activeEpoch;
  if (aRemoved != bRemoved) {
    final removed = aRemoved ? iMembership : eMembership;
    final active = aRemoved ? eMembership : iMembership;
    final observed =
        active.length == 3 &&
        (todayJsonObject(active[2])[removed[1]] as int? ?? 0) >=
            (removed[0] as int);
    if (incoming['todo_task_id'] != null && observed) activeEpoch = !aRemoved;
  } else if (!aRemoved &&
      membershipOrder != 0 &&
      (iMembership.length == 3 || eMembership.length == 3)) {
    activeEpoch = membershipOrder > 0;
  }
  final fields = <String, Object>{};
  for (final entry in todayFieldColumns.entries) {
    final key = entry.key;
    final a = iVersions[key] as List?;
    final b = eVersions[key] as List?;
    final iStamp = a ?? [0, ''];
    final eStamp = b ?? [0, ''];
    final order = _compareStamp(iStamp, eStamp);
    final bool takeIncoming;
    if (activeEpoch != null && key != 'legacy') {
      takeIncoming = activeEpoch;
    } else if (key == 'membership' && aRemoved != bRemoved) {
      takeIncoming = aRemoved;
    } else if (order != 0) {
      takeIncoming = order > 0;
    } else if (_manual(incoming) != _manual(existing)) {
      takeIncoming = _manual(incoming);
    } else {
      takeIncoming = incomingWins;
    }
    final version = takeIncoming ? a : b;
    if (version != null) fields[key] = version;
    final row = takeIncoming ? incoming : existing;
    for (final column in entry.value) {
      result[column] = row[column];
    }
  }
  result['field_versions'] = fields;
  final planDate = incoming['plan_date'] as String;
  final a = incoming['decision'];
  final b = existing['decision'];
  result['decision'] = a == null
      ? b
      : b == null ||
            TodayDecision.parse(
                  a,
                  planDate,
                ).compareTo(TodayDecision.parse(b, planDate)) >=
                0
      ? a
      : b;
  result['manual'] = _manual(incoming) || _manual(existing);
  result['carry_enabled'] = _eligible(incoming) || _eligible(existing);
  return result;
}

SyncRow mergeTodoDecisions(
  SyncRow incoming,
  SyncRow existing,
  bool incomingWins,
) {
  final result = {...(incomingWins ? incoming : existing)};
  final a = TodayDecision.log(incoming['today_decisions']);
  final b = TodayDecision.log(existing['today_decisions']);
  final log = {
    ...b,
    for (final entry in a.entries)
      if (!b.containsKey(entry.key) ||
          entry.value.compareTo(b[entry.key]!) >= 0)
        entry.key: entry.value,
  };
  result['today_decisions'] = {
    for (final entry in log.entries) entry.key: entry.value.toJson(),
  };
  if (latestTodayDecision(log) case final decision?) {
    result['completed_at'] = decision.completed == true ? decision.stamp : null;
  }
  return result;
}
