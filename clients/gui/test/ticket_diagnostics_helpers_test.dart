import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/tickets/ui/shared/ticket_diagnostics_helpers.dart';

void main() {
  group('summarizeTraceData', () {
    test('returns null for empty data or unrecognized keys', () {
      expect(summarizeTraceData(const {}), isNull);
      expect(summarizeTraceData(const {'foo': 'bar', 'count': 3}), isNull);
    });

    test('formats recognized fields in canonical order', () {
      final summary = summarizeTraceData(const {
        'role': 'coder',
        'profile': 'claude-code',
        'outcome': 'ok',
        'status': 'ignored-when-outcome-present',
        'failure': 'timeout',
        'verdict': 'approved',
        'reason': 'all checks passed',
        'durationMs': 1500,
        'costUsd': 0.01234,
      });

      expect(
        summary,
        '角色: coder · 执行器: claude-code · 结果: ok · 失败类型: timeout · '
        '结论: approved · 原因: all checks passed · 耗时: 1.5 秒 · 费用: \$0.0123',
      );
    });

    test(
      'falls back to status when outcome is absent and skips non-num metrics',
      () {
        final summary = summarizeTraceData(const {
          'role': 'reviewer',
          'status': 'running',
          'durationMs': '1500',
          'costUsd': '0.5',
        });

        expect(summary, '角色: reviewer · 状态: running');
      },
    );
  });

  group('deduplicateRunEntries', () {
    test('returns empty list for empty input', () {
      expect(deduplicateRunEntries(const []), isEmpty);
    });

    test(
      'suppresses assignment.started when matching assignment.ended exists',
      () {
        final entries = [
          const TraceEntryView(
            seq: 1,
            kind: 'assignment.started',
            assignmentId: 'A-1',
            at: 1000,
          ),
          const TraceEntryView(
            seq: 2,
            kind: 'assignment.ended',
            assignmentId: 'A-1',
            at: 2000,
          ),
          const TraceEntryView(
            seq: 3,
            kind: 'assignment.started',
            assignmentId: 'A-2',
            at: 3000,
          ),
        ];

        final result = deduplicateRunEntries(entries);
        expect(result.map((e) => (e.seq, e.kind, e.assignmentId)).toList(), [
          (2, 'assignment.ended', 'A-1'),
          (3, 'assignment.started', 'A-2'),
        ]);
      },
    );

    test(
      'suppresses duplicate assignment.started entries while preserving first',
      () {
        final entries = [
          const TraceEntryView(
            seq: 1,
            kind: 'assignment.started',
            assignmentId: 'A-dup',
            at: 1000,
          ),
          const TraceEntryView(
            seq: 2,
            kind: 'assignment.started',
            assignmentId: 'A-dup',
            at: 1100,
          ),
          const TraceEntryView(seq: 3, kind: 'assignment.started', at: 1200),
          const TraceEntryView(
            seq: 4,
            kind: 'role.reported',
            assignmentId: 'A-dup',
            at: 1300,
            data: {'direct': true},
          ),
        ];

        final result = deduplicateRunEntries(entries);
        expect(result.map((e) => e.seq).toList(), [1, 3, 4]);
      },
    );
  });

  group('isDirectSoloRun', () {
    test('returns true only for role.reported entries with direct == true', () {
      expect(
        isDirectSoloRun(
          const TraceEntryView(
            seq: 1,
            kind: 'role.reported',
            at: 1000,
            data: {'direct': true},
          ),
        ),
        isTrue,
      );
      expect(
        isDirectSoloRun(
          const TraceEntryView(
            seq: 2,
            kind: 'role.reported',
            at: 1000,
            data: {'direct': false},
          ),
        ),
        isFalse,
      );
      expect(
        isDirectSoloRun(
          const TraceEntryView(seq: 3, kind: 'role.reported', at: 1000),
        ),
        isFalse,
      );
      expect(
        isDirectSoloRun(
          const TraceEntryView(
            seq: 4,
            kind: 'assignment.ended',
            at: 1000,
            data: {'direct': true},
          ),
        ),
        isFalse,
      );
    });
  });
}
