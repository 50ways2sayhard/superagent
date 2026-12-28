import '../../../../core/models/hub_models.dart';
import '../../../../core/ui_labels.dart';

/// Formats key trace payload fields into a concise single-line summary.
String? summarizeTraceData(Map<String, dynamic> data) {
  if (data.isEmpty) return null;
  final parts = <String>[];
  if (data['role'] != null) parts.add('角色: ${data['role']}');
  if (data['profile'] != null) parts.add('执行器: ${data['profile']}');
  if (data['outcome'] != null) {
    parts.add('结果: ${data['outcome']}');
  } else if (data['status'] != null) {
    parts.add('状态: ${data['status']}');
  }
  if (data['failure'] != null) parts.add('失败类型: ${data['failure']}');
  if (data['verdict'] != null) parts.add('结论: ${data['verdict']}');
  if (data['reason'] != null) parts.add('原因: ${data['reason']}');
  if (data['durationMs'] is num) {
    parts.add(
      '耗时: ${formatDurationHuman((data['durationMs'] as num).toInt())}',
    );
  }
  if (data['costUsd'] is num) {
    parts.add('费用: \$${(data['costUsd'] as num).toStringAsFixed(4)}');
  }
  return parts.isNotEmpty ? parts.join(' · ') : null;
}

/// Deduplicates `assignment.started` entries when a matching `assignment.ended`
/// entry exists or when duplicate started entries share an assignment id.
List<TraceEntryView> deduplicateRunEntries(List<TraceEntryView> runEntries) {
  final endedIds = {
    for (final e in runEntries)
      if (e.kind == 'assignment.ended' && e.assignmentId != null)
        e.assignmentId!,
  };
  final seenStartedIds = <String>{};
  final runs = <TraceEntryView>[];
  for (final e in runEntries) {
    final aid = e.assignmentId;
    if (e.kind == 'assignment.started' && aid != null) {
      if (endedIds.contains(aid) || !seenStartedIds.add(aid)) continue;
    }
    runs.add(e);
  }
  return runs;
}

/// Returns whether [entry] represents a direct solo role execution.
bool isDirectSoloRun(TraceEntryView entry) =>
    entry.kind == 'role.reported' && entry.data['direct'] == true;
