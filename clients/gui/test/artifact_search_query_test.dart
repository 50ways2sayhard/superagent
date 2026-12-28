import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/search/structured_search_query.dart';
import 'package:superagent_gui/features/tickets/state/artifact_search_query.dart';

void main() {
  final sampleDeliverables = <DeliverableView>[
    const DeliverableView(
      reportId: 1,
      ticketId: 'T-101',
      ticketTitle: 'Fix cumulative usage',
      assignmentId: 'A-1',
      role: 'Coder',
      projectId: 'proj_sa',
      project: 'superagent',
      sourceSessionKind: 'ticket',
      status: 'ready',
      kind: 'report',
      title: 'Auth Audit Report',
      body: 'Detailed findings about token refresh and inbox delivery.',
      files: ['src/hub/auth.ts'],
      at: 1000,
    ),
    const DeliverableView(
      reportId: 2,
      ticketId: 'plan:inbox-test',
      ticketTitle: 'Inbox Test Plan',
      assignmentId: 'plan:7:artifact:spec',
      role: 'Writer',
      projectId: 'proj_app',
      project: 'my app',
      planId: 7,
      planSlug: 'inbox-test',
      planTitle: 'Inbox Test Plan',
      sourceSessionKind: 'plan',
      status: 'ready',
      kind: 'document',
      curated: true,
      title: 'Rollout Spec',
      body: 'Draft checklist for rollout.',
      links: ['https://example.com/spec'],
      at: 2000,
    ),
    const DeliverableView(
      reportId: 3,
      ticketId: 'T-202',
      ticketTitle: 'Open PR for parser',
      assignmentId: 'A-3',
      role: 'Reviewer',
      projectId: 'proj_sa',
      project: 'superagent',
      sourceSessionKind: 'ticket',
      status: 'waiting',
      kind: 'pr',
      title: 'Parser PR',
      body: 'Fix parser edge case.',
      pr: 'https://github.com/acme/superagent/pull/42',
      at: 3000,
    ),
    const DeliverableView(
      reportId: 4,
      ticketId: 'T-101',
      ticketTitle: 'Fix cumulative usage',
      assignmentId: 'A-4',
      role: 'Coder',
      project: 'superagent',
      status: 'ready',
      kind: 'handoff',
      title: 'Internal Handoff',
      body: 'Should always be excluded.',
      at: 4000,
    ),
  ];

  String? resolveProject(DeliverableView d) => d.project;

  group('parseArtifactSearchQuery', () {
    test(
      'parses qualifiers, aliases, negation, quotes, comma lists, and URLs',
      () {
        const input =
            'kind:document,report -role:Coder project:"my app" repo:superagent '
            'https://github.com/org/repo/pull/1 "auth audit" -draft -';
        final parsed = parseArtifactSearchQuery(input);
        expect(parsed.tokens.length, 8);

        final t0 = parsed.tokens[0];
        expect(t0.kind, StructuredTokenKind.qualifier);
        expect(t0.qualifierKey, 'type');
        expect(t0.rawKey, 'kind');
        expect(t0.negated, isFalse);
        expect(t0.values, ['document', 'report']);
        expect(t0.start, 0);
        expect(t0.colonIndex, 4);
        expect(t0.valueStart, 5);
        expect(t0.end, 'kind:document,report'.length);

        final t1 = parsed.tokens[1];
        expect(t1.kind, StructuredTokenKind.qualifier);
        expect(t1.qualifierKey, 'role');
        expect(t1.negated, isTrue);
        expect(t1.values, ['Coder']);

        final t2 = parsed.tokens[2];
        expect(t2.kind, StructuredTokenKind.qualifier);
        expect(t2.qualifierKey, 'project');
        expect(t2.isQuoted, isTrue);
        expect(t2.values, ['my app']);

        final t3 = parsed.tokens[3];
        expect(t3.kind, StructuredTokenKind.qualifier);
        expect(t3.qualifierKey, 'project');
        expect(t3.values, ['superagent']);

        final t4 = parsed.tokens[4];
        expect(t4.kind, StructuredTokenKind.text);
        expect(t4.term, 'https://github.com/org/repo/pull/1');

        final t5 = parsed.tokens[5];
        expect(t5.kind, StructuredTokenKind.text);
        expect(t5.isQuoted, isTrue);
        expect(t5.term, 'auth audit');

        final t6 = parsed.tokens[6];
        expect(t6.kind, StructuredTokenKind.text);
        expect(t6.negated, isTrue);
        expect(t6.term, 'draft');

        final t7 = parsed.tokens[7];
        expect(t7.kind, StructuredTokenKind.text);
        expect(t7.negated, isFalse);
        expect(t7.term, '');
        expect(t7.hasValue, isFalse);
      },
    );

    test('handles unclosed quotes gracefully while typing', () {
      final parsed = parseArtifactSearchQuery('project:"my');
      expect(parsed.tokens.length, 1);
      final t = parsed.tokens.first;
      expect(t.kind, StructuredTokenKind.qualifier);
      expect(t.qualifierKey, 'project');
      expect(t.values, ['my']);
      expect(t.isQuoted, isTrue);
    });

    test('treats unknown colon tokens like times as plain text', () {
      final parsed = parseArtifactSearchQuery('12:30 foo:bar');
      expect(parsed.activeQualifiers, isEmpty);
      expect(parsed.textTokens.map((t) => t.term).toList(), [
        '12:30',
        'foo:bar',
      ]);
    });
  });

  group('matchesArtifactSearchQuery', () {
    List<int> matchIds(String raw) {
      final q = parseArtifactSearchQuery(raw);
      return [
        for (final d in sampleDeliverables)
          if (matchesArtifactSearchQuery(
            q,
            d,
            resolvedProject: resolveProject(d),
          ))
            d.reportId,
      ];
    }

    test('always excludes handoffs even on empty query', () {
      expect(matchIds(''), [1, 2, 3]);
      expect(matchIds('-'), [1, 2, 3]);
      expect(matchIds('project:'), [1, 2, 3]);
    });

    test('supports AND across qualifiers and OR within same qualifier', () {
      expect(matchIds('project:superagent role:Coder'), [1]);
      expect(matchIds('role:Coder role:Reviewer'), [1, 3]);
      expect(matchIds('type:document,report'), [1, 2]);
      expect(matchIds('type:报告'), [1]);
      expect(matchIds('type:doc'), [2]);
    });

    test('supports negation on qualifiers and text terms', () {
      expect(matchIds('-role:Coder'), [2, 3]);
      expect(matchIds('-type:file,pr'), [2]);
      expect(matchIds('inbox -draft'), [1]);
      expect(matchIds('-project:"my app"'), [1, 3]);
    });

    test('supports is:, has:, plan:, ticket:, and status: qualifiers', () {
      expect(matchIds('is:curated'), [2]);
      expect(matchIds('is:精选'), [2]);
      expect(matchIds('is:pr'), [3]);
      expect(matchIds('is:file'), [1]);
      expect(matchIds('is:plan'), [2]);
      expect(matchIds('is:ticket'), [1, 3]);
      expect(matchIds('has:file'), [1]);
      expect(matchIds('has:link'), [2]);
      expect(matchIds('has:pr'), [3]);
      expect(matchIds('plan:inbox-test'), [2]);
      expect(matchIds('plan:#7'), [2]);
      expect(matchIds('ticket:T-202'), [3]);
      expect(matchIds('status:等待确认'), [3]);
      expect(matchIds('status:waiting'), [3]);
    });

    test('matches free-text multi-word queries across metadata and body', () {
      expect(matchIds('auth token'), [1]);
      expect(matchIds('"my app" rollout'), [2]);
      expect(matchIds('src/hub/auth.ts'), [1]);
      expect(matchIds('pull/42'), [3]);
      expect(matchIds('结项'), isEmpty);
      expect(matchIds('报告'), [1]);
    });
  });

  group('Facets and autocomplete suggestions', () {
    late StructuredSearchFacets facets;

    setUp(() {
      facets = buildArtifactSearchFacets(
        sampleDeliverables,
        resolveProject: resolveProject,
      );
    });

    test('empty input suggests qualifiers and quick filters', () {
      final state = computeStructuredSuggestions(
        '',
        0,
        kArtifactSearchSchema,
        facets,
      );
      expect(state.mode, StructuredSuggestionMode.qualifiers);
      final qualIds = state.items
          .where((i) => i.kind == StructuredSuggestionKind.qualifier)
          .map((i) => i.insertText)
          .toList();
      expect(
        qualIds,
        containsAll(['type:', 'project:', 'role:', 'is:', 'plan:', 'ticket:']),
      );
      final quickIds = state.items
          .where((i) => i.kind == StructuredSuggestionKind.quickFilter)
          .map((i) => i.insertText)
          .toList();
      expect(quickIds, ['is:curated', 'is:pr', 'is:file', 'is:plan']);
    });

    test('prefix matches qualifiers strictly without triggering on plain search words', () {
      expect(
        computeStructuredSuggestions(
          'pro',
          3,
          kArtifactSearchSchema,
          facets,
        ).items.map((i) => i.insertText).toList(),
        ['project:'],
      );
      expect(
        computeStructuredSuggestions(
          '项目',
          2,
          kArtifactSearchSchema,
          facets,
        ).items.map((i) => i.insertText).toList(),
        ['project:'],
      );
      expect(
        computeStructuredSuggestions(
          '-r',
          2,
          kArtifactSearchSchema,
          facets,
        ).items.map((i) => i.syntaxBadge).toList(),
        ['-role:'],
      );
      expect(
        computeStructuredSuggestions(
          'report',
          6,
          kArtifactSearchSchema,
          facets,
        ).mode,
        StructuredSuggestionMode.none,
      );
      expect(
        computeStructuredSuggestions(
          'beta/api',
          8,
          kArtifactSearchSchema,
          facets,
        ).mode,
        StructuredSuggestionMode.none,
      );
      expect(
        computeStructuredSuggestions(
          'inbox',
          5,
          kArtifactSearchSchema,
          facets,
        ).mode,
        StructuredSuggestionMode.none,
      );
    });

    test('value suggestions support prefix filtering, negation, Chinese labels, and selected flags', () {
      final projState = computeStructuredSuggestions(
        'project:',
        8,
        kArtifactSearchSchema,
        facets,
      );
      expect(projState.mode, StructuredSuggestionMode.qualifierValues);
      expect(projState.activeQualifierKey, 'project');
      expect(projState.items.map((i) => i.insertText).toList(), [
        'superagent',
        'my app',
      ]);
      expect(projState.items.first.count, 2);

      final selectedState = computeStructuredSuggestions(
        'role:Coder',
        10,
        kArtifactSearchSchema,
        facets,
      );
      expect(selectedState.items.single.selected, isTrue);

      final negatedState = computeStructuredSuggestions(
        '-role:co',
        8,
        kArtifactSearchSchema,
        facets,
      );
      expect(negatedState.negated, isTrue);
      expect(negatedState.items.map((i) => i.insertText).toList(), ['Coder']);

      final zhTypeState = computeStructuredSuggestions(
        'type:报',
        6,
        kArtifactSearchSchema,
        facets,
      );
      expect(zhTypeState.items.map((i) => i.insertText).toList(), ['report']);
    });

    test('applyStructuredSuggestion quotes spaces, keeps qualifier open, and toggles quick filters', () {
      final qualState = computeStructuredSuggestions(
        'pro',
        3,
        kArtifactSearchSchema,
        facets,
      );
      final afterQual = applyStructuredSuggestion(
        'pro',
        qualState,
        qualState.items.single,
        kArtifactSearchSchema,
      );
      expect(afterQual.text, 'project:');
      expect(afterQual.cursorOffset, 8);
      expect(qualState.items.single.closeAfterApply, isFalse);

      final valState = computeStructuredSuggestions(
        'project:',
        8,
        kArtifactSearchSchema,
        facets,
      );
      final myApp = valState.items.firstWhere((i) => i.insertText == 'my app');
      final afterVal = applyStructuredSuggestion(
        'project:',
        valState,
        myApp,
        kArtifactSearchSchema,
      );
      expect(afterVal.text, 'project:"my app" ');
      expect(afterVal.cursorOffset, afterVal.text.length);
      expect(myApp.closeAfterApply, isTrue);

      final quickState = computeStructuredSuggestions(
        'is:curated ',
        11,
        kArtifactSearchSchema,
        facets,
      );
      final curatedQuick = quickState.items.firstWhere(
        (i) => i.insertText == 'is:curated',
      );
      expect(curatedQuick.selected, isTrue);
      final afterToggleOff = applyStructuredSuggestion(
        'is:curated ',
        quickState,
        curatedQuick,
        kArtifactSearchSchema,
      );
      expect(afterToggleOff.text, '');
      expect(afterToggleOff.cursorOffset, 0);
    });

    test('removeStructuredToken collapses whitespace cleanly', () {
      const raw = 'project:superagent -role:Coder inbox';
      final parsed = parseArtifactSearchQuery(raw);
      expect(removeStructuredToken(raw, parsed.tokens[0]), '-role:Coder inbox');
      expect(
        removeStructuredToken(raw, parsed.tokens[1]),
        'project:superagent inbox',
      );
      expect(
        removeStructuredToken(raw, parsed.tokens[2]),
        'project:superagent -role:Coder',
      );
    });
  });
}
