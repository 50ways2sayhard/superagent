import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/protocol/superagent_client.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/ui_labels.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_merge.dart';
import 'package:superagent_gui/core/widgets/person_source_avatar.dart';
import 'package:superagent_gui/core/widgets/uniform_selection_area.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// In-memory [WebSocketChannel] for driving pushed frames into a client.
class _FakeWsChannel extends StreamChannelMixin<dynamic>
    implements WebSocketChannel {
  final StreamController<dynamic> _incoming = StreamController<dynamic>();
  final StreamController<dynamic> _outgoing =
      StreamController<dynamic>.broadcast();
  final Future<void> _readyFuture;

  _FakeWsChannel({Future<void>? ready})
    : _readyFuture = ready ?? Future<void>.value();

  void push(String frame) => _incoming.add(frame);

  void pushError(Object error) => _incoming.addError(error);

  Future<void> close() async {
    await _incoming.close();
    await _outgoing.close();
  }

  @override
  Stream<dynamic> get stream => _incoming.stream;

  @override
  WebSocketSink get sink => _FakeWsSink(_outgoing);

  @override
  String? get protocol => null;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  Future<void> get ready => _readyFuture;
}

class _FakeWsSink implements WebSocketSink {
  _FakeWsSink(this._controller);

  final StreamController<dynamic> _controller;

  @override
  void add(dynamic data) => _controller.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _controller.addError(error, stackTrace);

  @override
  Future<dynamic> addStream(Stream<dynamic> stream) =>
      _controller.addStream(stream);

  @override
  Future<dynamic> close([int? closeCode, String? closeReason]) =>
      _controller.close();

  @override
  Future<dynamic> get done => _controller.done;
}

class _FakeSelectable extends ChangeNotifier with Selectable {
  _FakeSelectable(this._geometry, this._boxes);

  final SelectionGeometry _geometry;
  final List<Rect> _boxes;

  @override
  SelectionGeometry get value => _geometry;
  @override
  List<Rect> get boundingBoxes => _boxes;
  @override
  int get contentLength => 1;
  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) =>
      SelectionResult.none;
  @override
  SelectedContent? getSelectedContent() => null;
  @override
  SelectedContentRange? getSelection() => null;
  @override
  Size get size => Size.zero;
  @override
  Matrix4 getTransformTo(RenderObject? ancestor) => Matrix4.identity();
  @override
  void pushHandleLayers(LayerLink? startHandle, LayerLink? endHandle) {}
}

void main() {
  group('TicketPhase & WindowSizeClass contracts', () {
    test('maps every Hub Phase (including person/answer and unknown person/*) without falling back to idle', () {
      expect(TicketPhase.fromWire('person/review'), TicketPhase.personReview);
      expect(TicketPhase.fromWire('person/answer'), TicketPhase.personAnswer);
      expect(TicketPhase.fromWire('person/blocked'), TicketPhase.personBlocked);
      expect(TicketPhase.fromWire('person/failed'), TicketPhase.personFailed);
      expect(TicketPhase.fromWire('person/answer').needsPerson, isTrue);
      expect(TicketPhase.fromWire('person/future-subkind').needsPerson, isTrue);
      expect(TicketPhase.fromWire('working/queued'), TicketPhase.workingQueued);
      expect(TicketPhase.fromWire('working'), TicketPhase.working);
      expect(TicketPhase.fromWire('idle'), TicketPhase.idle);
      expect(TicketPhase.fromWire('ended'), TicketPhase.ended);
      expect(TicketPhase.fromWire('archived'), TicketPhase.archived);
      expect(TicketPhase.fromWire('brand-new-non-person'), TicketPhase.unknown);
      expect(TicketPhase.working.isInProgress, isTrue);
      expect(TicketPhase.workingQueued.isInProgress, isTrue);
      expect(TicketPhase.idle.isInProgress, isTrue);
      expect(TicketPhase.ended.isEnded, isTrue);
      expect(TicketPhase.ended.isInactive, isTrue);
      expect(TicketPhase.ended.canArchive, isTrue);
      expect(TicketPhase.personReview.canArchive, isTrue);
      expect(TicketPhase.archived.isArchived, isTrue);
      expect(TicketPhase.archived.isInactive, isTrue);

      final parsed = TicketSummary.fromJson({
        'id': 'T-time-1',
        'shortName': 'metering-api',
        'title': 'Meter API calls',
        'phase': 'working',
        'createdAt': 1700000000000,
        'updatedAt': 1700000120000,
      });
      expect(parsed.createdAt, 1700000000000);
      expect(parsed.updatedAt, 1700000120000);
      expect(TicketPhase.archived.canArchive, isFalse);
    });

    test(
      'TicketSummary echoes the worker that ran, and phase patches keep it',
      () {
        final ran = TicketSummary.fromJson({
          'id': 'T-w-1',
          'shortName': 't-w-1',
          'phase': 'working',
          'role': 'coder',
          'worker': {'profile': 'codex', 'agent': 'codex', 'kind': 'work'},
        });
        final reviewing = TicketSummary.fromJson({
          'id': 'T-w-2',
          'shortName': 't-w-2',
          'phase': 'working',
          'worker': {'profile': 'scout', 'agent': 'pi', 'kind': 'review'},
        });
        final queued = TicketSummary.fromJson({
          'id': 'T-w-3',
          'shortName': 't-w-3',
          'phase': 'working/queued',
        });

        expect(
          ran.worker,
          const TicketWorker(profile: 'codex', agent: 'codex', kind: 'work'),
        );
        expect(reviewing.worker?.isReview, isTrue);
        expect(queued.worker, isNull);
        // A phase patch must not make the echoed worker disappear until the
        // next list refresh.
        expect(
          ticketWithPhase(ran, TicketPhase.personReview, null).worker,
          ran.worker,
        );
      },
    );

    test('WindowSizeClass breakpoints match 600px and 1024px thresholds', () {
      expect(WindowSizeClass.fromWidth(599), WindowSizeClass.compact);
      expect(WindowSizeClass.fromWidth(600), WindowSizeClass.medium);
      expect(WindowSizeClass.fromWidth(1023), WindowSizeClass.medium);
      expect(WindowSizeClass.fromWidth(1024), WindowSizeClass.expanded);
    });

    test('native platform manifests declare outbound network and local HTTP permissions', () {
      final entitlementPattern = RegExp(
        r'<key>com\.apple\.security\.network\.client</key>\s*<true/>',
      );
      final filePickerEntitlementPattern = RegExp(
        r'<key>com\.apple\.security\.files\.user-selected\.read-only</key>\s*<true/>',
      );
      final sandboxDisabledPattern = RegExp(
        r'<key>com\.apple\.security\.app-sandbox</key>\s*<false/>',
      );
      final debugEntitlements = File('macos/Runner/DebugProfile.entitlements')
          .readAsStringSync();
      final releaseEntitlements = File('macos/Runner/Release.entitlements')
          .readAsStringSync();
      expect(entitlementPattern.hasMatch(debugEntitlements), isTrue);
      expect(entitlementPattern.hasMatch(releaseEntitlements), isTrue);
      expect(filePickerEntitlementPattern.hasMatch(debugEntitlements), isTrue);
      expect(
        filePickerEntitlementPattern.hasMatch(releaseEntitlements),
        isTrue,
      );
      // Local Hub supervisor spawns local node/superagent and reads ~/.superagent/.
      expect(sandboxDisabledPattern.hasMatch(debugEntitlements), isTrue);
      expect(sandboxDisabledPattern.hasMatch(releaseEntitlements), isTrue);

      final localNetPattern = RegExp(
        r'<key>NSAllowsLocalNetworking</key>\s*<true/>',
      );
      final macosPlist = File('macos/Runner/Info.plist').readAsStringSync();
      final iosPlist = File('ios/Runner/Info.plist').readAsStringSync();
      expect(localNetPattern.hasMatch(macosPlist), isTrue);
      expect(localNetPattern.hasMatch(iosPlist), isTrue);

      final androidManifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(
        RegExp(
          r'<uses-permission\s+android:name="android\.permission\.INTERNET"\s*/>',
        ).hasMatch(androidManifest),
        isTrue,
      );

      // url_launcher needs a VIEW/https query for launchUrl on Android 11+.
      expect(
        RegExp(
          r'<action\s+android:name="android\.intent\.action\.VIEW"\s*/>\s*'
          r'<data\s+android:scheme="https"\s*/>',
        ).hasMatch(androidManifest),
        isTrue,
      );
    });

    test('macOS immersive titlebar forwards header clicks to FlutterView and cleans up after performDrag', () {
      final windowSwift = File('macos/Runner/MainFlutterWindow.swift')
          .readAsStringSync();

      // Guard only applies when the unified immersive toolbar is enabled.
      expect(windowSwift.contains('.fullSizeContentView'), isTrue);
      expect(windowSwift.contains('NSToolbar('), isTrue);

      // Must disable native Customize Toolbar right-click sheet.
      expect(
        windowSwift.contains('toolbar.allowsUserCustomization = false'),
        isTrue,
      );

      // Must intercept titlebar-band mouse events in sendEvent and forward to
      // contentView while preserving native traffic light button hit-testing.
      expect(
        windowSwift.contains('override func sendEvent(_ event: NSEvent)'),
        isTrue,
      );
      expect(windowSwift.contains('self.contentLayoutRect.maxY'), isTrue);
      expect(windowSwift.contains('standardWindowButton('), isTrue);
      expect(windowSwift.contains('contentView.hitTest('), isTrue);
      expect(windowSwift.contains('target.mouseDown(with: event)'), isTrue);
      expect(windowSwift.contains('target.mouseUp(with: event)'), isTrue);

      // Must synthesize mouseUp after performDrag so Flutter does not stick,
      // and must validate left-mouse drag events before calling performDrag
      // or reading `NSEvent.eventNumber` (AppKit asserts on non-mouse events).
      expect(windowSwift.contains('resolveLeftMouseDragEvent('), isTrue);
      expect(windowSwift.contains('synthesizedLeftMouseUp('), isTrue);
      expect(
        windowSwift.contains(
          '.leftMouseDown || event.type == .leftMouseDragged',
        ),
        isTrue,
      );
      expect(windowSwift.contains('window.performDrag(with: event)'), isTrue);
      expect(windowSwift.contains('with: .leftMouseUp'), isTrue);
    });
  });

  group('uniformLineHeightRects', () {
    Rect r(double left, double top, double right, double bottom) =>
        Rect.fromLTRB(left, top, right, bottom);

    test('lifts same-line boxes to the line\'s tallest top and bottom', () {
      // A short Latin run bracketed by taller CJK runs on one line.
      final result = uniformLineHeightRects([
        r(0, 2, 40, 22),
        r(40, 5, 90, 19),
        r(90, 2, 130, 22),
      ]);
      expect(result, [r(0, 2, 40, 22), r(40, 2, 90, 22), r(90, 2, 130, 22)]);
    });

    test('keeps separate line bands on multi-line selections', () {
      final result = uniformLineHeightRects([
        r(0, 0, 60, 20), // line 1
        r(0, 24, 30, 40), // line 2, shorter run
        r(30, 22, 80, 44), // line 2, taller run
      ]);
      expect(result, [r(0, 0, 60, 20), r(0, 22, 30, 44), r(30, 22, 80, 44)]);
    });

    test('passes through empty and single-box selections', () {
      expect(uniformLineHeightRects(const []), isEmpty);
      final single = [r(0, 3, 50, 15)];
      expect(uniformLineHeightRects(single), same(single));
    });
  });

  group('stitchHorizontalSelectionGaps', () {
    test('bridges narrow gaps on the same visual line only', () {
      final result = stitchHorizontalSelectionGaps([
        const Rect.fromLTRB(0, 0, 20, 20),
        const Rect.fromLTRB(28, 0, 50, 20),
        const Rect.fromLTRB(80, 0, 100, 20),
        const Rect.fromLTRB(0, 40, 20, 60),
      ]);
      expect(
        result.any(
          (rect) =>
              rect.left == 20 &&
              rect.right == 28 &&
              rect.top == 0 &&
              rect.bottom == 20,
        ),
        isTrue,
      );
      expect(
        result.any((rect) => rect.left == 50 && rect.right == 80),
        isFalse,
      );
      expect(
        result.any((rect) => rect.top == 20 && rect.bottom == 40),
        isFalse,
      );
    });
  });

  group('healedSelectionRects', () {
    Selectable leaf({List<Rect>? rects, List<Rect>? boxes}) => _FakeSelectable(
      SelectionGeometry(
        status: SelectionStatus.none,
        hasContent: true,
        selectionRects: rects ?? const [],
      ),
      boxes ?? const [],
    );

    test('returns reported rects when present, ignoring the span', () {
      final rects = [Rect.fromLTWH(0, 0, 10, 10)];
      final result = healedSelectionRects(
        leaf(rects: rects),
        spanTop: 50,
        spanBottom: 150,
      );
      expect(result, same(rects));
    });

    test('returns empty without span geometry', () {
      final result = healedSelectionRects(
        leaf(boxes: [Rect.fromLTWH(0, 100, 200, 20)]),
      );
      expect(result, isEmpty);
    });

    test('heals a leaf strictly inside the selection span', () {
      final boxes = [Rect.fromLTWH(0, 100, 200, 20)];
      final result = healedSelectionRects(
        leaf(boxes: boxes),
        spanTop: 50,
        spanBottom: 150,
      );
      expect(result, same(boxes));
    });

    test('does not heal a leaf touching a selection edge', () {
      expect(
        healedSelectionRects(
          leaf(boxes: [Rect.fromLTWH(0, 40, 200, 60)]),
          spanTop: 50,
          spanBottom: 150,
        ),
        isEmpty,
      );
      expect(
        healedSelectionRects(
          leaf(boxes: [Rect.fromLTWH(0, 140, 200, 160)]),
          spanTop: 50,
          spanBottom: 150,
        ),
        isEmpty,
      );
    });
  });

  group('SuperAgentClient HTTP transport', () {
    test('sends POST /api/v1/<op> with Bearer token and parses JSON', () async {
      late http.Request captured;
      final mockHttp = MockClient((req) async {
        captured = req;
        if (req.url.path == '/api/v1/whoami') {
          return http.Response(
            jsonEncode({'login': 'alice', 'admin': true}),
            200,
          );
        }
        return http.Response(jsonEncode({'error': 'not found'}), 404);
      });

      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788/',
        token: '-secret-token',
        httpClient: mockHttp,
      );

      final user = await client.whoami();
      expect(user, const HubUser(login: 'alice', admin: true));
      expect(captured.method, 'POST');
      expect(captured.url.toString(), 'http://127.0.0.1:7788/api/v1/whoami');
      expect(captured.headers['authorization'], 'Bearer -secret-token');
      await client.close();
    });

    test(
      'health() reads the Hub build identity with an unauthenticated GET',
      () async {
        late http.Request captured;
        final mockHttp = MockClient((req) async {
          captured = req;
          return http.Response(
            jsonEncode({
              'service': 'superagent-hub',
              'ok': true,
              'pid': 7,
              'commit': '40603f36b3e987f59fa6519800ededb4c5195239',
              'dirty': true,
              'startedAt': 1700000000000,
            }),
            200,
          );
        });

        final client = SuperAgentClient(
          baseUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
          httpClient: mockHttp,
        );

        final build = await client.health();
        expect(build.commit, '40603f36b3e987f59fa6519800ededb4c5195239');
        expect(build.dirty, isTrue);
        expect(build.startedAt, 1700000000000);
        expect(captured.method, 'GET');
        expect(captured.url.toString(), 'http://127.0.0.1:7788/api/v1/health');
        expect(captured.headers.containsKey('authorization'), isFalse);
        await client.close();
      },
    );

    test(
      'health() tolerates a Hub without build fields and maps failures',
      () async {
        final oldHub = SuperAgentClient(
          baseUrl: 'http://127.0.0.1:7788',
          token: '',
          httpClient: MockClient(
            (_) async => http.Response(
              jsonEncode({'service': 'superagent-hub', 'ok': true, 'pid': 7}),
              200,
            ),
          ),
        );
        final legacy = await oldHub.health();
        expect(legacy.commit, isNull);
        expect(legacy.dirty, isFalse);
        expect(legacy.startedAt, isNull);
        await oldHub.close();

        final failing = SuperAgentClient(
          baseUrl: 'http://127.0.0.1:7788',
          token: '',
          httpClient: MockClient((_) async => http.Response('nope', 503)),
        );
        await expectLater(
          failing.health(),
          throwsA(
            isA<SuperAgentApiException>().having(
              (e) => e.status,
              'status',
              503,
            ),
          ),
        );
        await failing.close();

        final unreachable = SuperAgentClient(
          baseUrl: 'http://127.0.0.1:7788',
          token: '',
          httpClient: MockClient(
            (_) async => throw const SocketException('connection refused'),
          ),
        );
        await expectLater(
          unreachable.health(),
          throwsA(
            isA<SuperAgentApiException>().having(
              (e) => e.status,
              'status',
              503,
            ),
          ),
        );
        await unreachable.close();
      },
    );

    test('throws SuperAgentApiException on non-200 HTTP response', () async {
      final mockHttp = MockClient((_) async {
        return http.Response(
          jsonEncode({'error': 'unknown or missing token'}),
          401,
        );
      });

      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'bad-token',
        httpClient: mockHttp,
      );

      await expectLater(
        client.whoami(),
        throwsA(
          isA<SuperAgentApiException>()
              .having((e) => e.status, 'status', 401)
              .having((e) => e.message, 'message', 'unknown or missing token'),
        ),
      );
      await client.close();
    });

    test(
      'pushed hub.changed WS frames surface on the hubChanges stream',
      () async {
        final channel = _FakeWsChannel();
        final client = SuperAgentClient(
          baseUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
          wsConnector: (_) => channel,
        );
        addTearDown(client.close);
        await client.connectWebSocket();

        final events = <HubChangeEvent>[];
        final sub = client.hubChanges.listen(events.add);
        addTearDown(sub.cancel);

        channel.push(jsonEncode({'event': 'hub.changed', 'kind': 'projects'}));
        channel.push(
          jsonEncode({
            'event': 'hub.changed',
            'kind': 'ticket',
            'ticketId': 'T-1',
          }),
        );
        // Non-change frames (RPC responses, ui.action) must not leak through.
        channel.push(
          jsonEncode({
            'event': 'ui.action',
            'actionId': 'ui-1',
            'kind': 'navigate',
            'payload': <String, dynamic>{},
            'at': 1,
          }),
        );
        channel.push(jsonEncode({'id': '7', 'ok': true, 'data': {}}));
        await pumpEventQueue();

        expect(events.length, 2);
        expect(events[0], const HubChangeEvent(kind: 'projects'));
        expect(
          events[1],
          const HubChangeEvent(kind: 'ticket', ticketId: 'T-1'),
        );
      },
    );

    test('previewSubscribeLogs uses WS directly, checks subscribed == true, and never falls back to HTTP', () async {
      final channel = _FakeWsChannel();
      var httpRequests = 0;
      final httpClient = MockClient((req) async {
        httpRequests++;
        return http.Response(
          jsonEncode({'workspaceRoot': '/repo', 'subscribed': false}),
          200,
        );
      });
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok-alice',
        httpClient: httpClient,
        wsConnector: (_) => channel,
      );
      addTearDown(client.close);
      await client.connectWebSocket();

      final sent = <Map<String, dynamic>>[];
      final outSub = channel._outgoing.stream.listen((raw) {
        final frame = jsonDecode(raw as String) as Map<String, dynamic>;
        sent.add(frame);
        final id = frame['id'] as String;
        if (sent.length == 1) {
          // Server explicitly reports subscribed: false.
          channel.push(
            jsonEncode({
              'id': id,
              'ok': true,
              'data': {'workspaceRoot': '/repo', 'subscribed': false},
            }),
          );
        } else if (sent.length == 2) {
          // Server returns 503 over WS; must not fall back to HTTP.
          channel.push(
            jsonEncode({
              'id': id,
              'ok': false,
              'status': 503,
              'error': 'unavailable',
            }),
          );
        } else if (sent.length == 3) {
          // Server confirms live WS subscription.
          channel.push(
            jsonEncode({
              'id': id,
              'ok': true,
              'data': {'workspaceRoot': '/repo', 'subscribed': true},
            }),
          );
        }
      });
      addTearDown(outSub.cancel);

      expect(await client.previewSubscribeLogs(project: 'web'), isFalse);
      expect(await client.previewSubscribeLogs(project: 'web'), isFalse);
      expect(await client.previewSubscribeLogs(project: 'web'), isTrue);
      expect(httpRequests, 0);
    });

    test('previewSubscribeLogs and previewUnsubscribeLogs forward subscription token over WS', () async {
      final channel = _FakeWsChannel();
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok-alice',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
        wsConnector: (_) => channel,
      );
      addTearDown(client.close);
      await client.connectWebSocket();

      final sent = <Map<String, dynamic>>[];
      final outSub = channel._outgoing.stream.listen((raw) {
        final frame = jsonDecode(raw as String) as Map<String, dynamic>;
        sent.add(frame);
        final id = frame['id'] as String;
        if (frame['op'] == 'preview/logs/subscribe') {
          channel.push(
            jsonEncode({
              'id': id,
              'ok': true,
              'data': {'workspaceRoot': '/repo', 'subscribed': true},
            }),
          );
        } else {
          channel.push(
            jsonEncode({
              'id': id,
              'ok': true,
              'data': {'unsubscribed': true},
            }),
          );
        }
      });
      addTearDown(outSub.cancel);

      expect(
        await client.previewSubscribeLogs(
          project: 'web',
          token: 'preview-sub-42',
        ),
        isTrue,
      );
      await client.previewUnsubscribeLogs(token: 'preview-sub-42');

      expect(sent, hasLength(2));
      expect(sent[0]['op'], 'preview/logs/subscribe');
      expect(
        (sent[0]['body'] as Map<String, dynamic>)['token'],
        'preview-sub-42',
      );
      expect(sent[1]['op'], 'preview/logs/unsubscribe');
      expect(
        (sent[1]['body'] as Map<String, dynamic>)['token'],
        'preview-sub-42',
      );
    });

    test('stalled HTTP RPC and health() calls reject with 408 within configured timeouts', () async {
      final stalledHttp = MockClient((_) => Completer<http.Response>().future);
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok-alice',
        httpClient: stalledHttp,
        requestTimeout: const Duration(milliseconds: 50),
        healthTimeout: const Duration(milliseconds: 25),
      );
      addTearDown(client.close);

      await expectLater(
        client.status(),
        throwsA(
          isA<SuperAgentApiException>().having((e) => e.status, 'status', 408),
        ),
      );
      await expectLater(
        client.health(),
        throwsA(
          isA<SuperAgentApiException>().having((e) => e.status, 'status', 408),
        ),
      );
    });

    test('long-poll waitMs extends HTTP timeout bound beyond default requestTimeout', () async {
      final delayedHttp = MockClient((req) async {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        return http.Response(
          jsonEncode({
            'ticketId': 'T-1',
            'messages': const <dynamic>[],
            'cursor': 0,
            'activity': const <dynamic>[],
            'activityCursor': 0,
          }),
          200,
        );
      });
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok-alice',
        httpClient: delayedHttp,
        requestTimeout: const Duration(milliseconds: 25),
      );
      addTearDown(client.close);

      // Without waitMs, 60ms exceeds the 25ms requestTimeout -> 408.
      await expectLater(
        client.updates(ref: 'T-1', waitMs: 0),
        throwsA(
          isA<SuperAgentApiException>().having((e) => e.status, 'status', 408),
        ),
      );

      // With waitMs > 0, the timeout bound extends to waitMs + buffer -> succeeds.
      final snap = await client.updates(ref: 'T-1', waitMs: 100);
      expect(snap.cursor, 0);
    });

    test(
      'updates sends includeInputs only when true and parses optional inputs',
      () async {
        final sentBodies = <Map<String, dynamic>>[];
        final mockHttp = MockClient((req) async {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          sentBodies.add(body);
          final includeInputs = body['includeInputs'] == true;
          return http.Response(
            jsonEncode({
              'ticketId': 'T-1',
              'messages': const <dynamic>[],
              'cursor': 0,
              'activity': const <dynamic>[],
              if (includeInputs)
                'inputs': const [
                  {
                    'id': 'trigger:gui:instruct:r-1',
                    'source': 'gui',
                    'author': 'alice',
                    'text': 'ship it',
                    'at': 1234,
                  },
                ],
              'settled': true,
            }),
            200,
          );
        });
        final client = SuperAgentClient(
          baseUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
          httpClient: mockHttp,
        );
        addTearDown(client.close);

        final withoutInputs = await client.updates(ref: 'T-1', waitMs: 0);
        expect(sentBodies[0].containsKey('includeInputs'), isFalse);
        expect(withoutInputs.inputs, isNull);

        final withInputs = await client.updates(
          ref: 'T-1',
          waitMs: 0,
          includeInputs: true,
        );
        expect(sentBodies[1]['includeInputs'], isTrue);
        expect(withInputs.inputs, hasLength(1));
        expect(withInputs.inputs!.first.id, 'trigger:gui:instruct:r-1');
        expect(withInputs.inputs!.first.text, 'ship it');
      },
    );

    test('updates sends includeMessages=false and inputsAfter, parses inputsCursor, and messages parses assignee', () async {
      final sentBodies = <Map<String, dynamic>>[];
      final mockHttp = MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        sentBodies.add(body);
        if (req.url.path.endsWith('/messages')) {
          return http.Response(
            jsonEncode({
              'messages': const <dynamic>[],
              'inputs': const <dynamic>[],
              'activity': const <dynamic>[],
              'assignee': const {'agent': 'claude_code', 'profile': 'claude'},
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'ticketId': 'T-1',
            'messages': const <dynamic>[],
            'cursor': 4,
            'activity': const <dynamic>[],
            'inputs': const [
              {
                'id': 'input:7',
                'source': 'gui',
                'author': 'alice',
                'text': 'delta input',
                'at': 2000,
              },
            ],
            'inputsCursor': 7,
            'settled': true,
          }),
          200,
        );
      });
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok-alice',
        httpClient: mockHttp,
      );
      addTearDown(client.close);

      final snap = await client.updates(
        ref: 'T-1',
        after: 4,
        waitMs: 0,
        includeMessages: false,
        inputsAfter: 5,
      );
      expect(sentBodies[0]['includeMessages'], isFalse);
      expect(sentBodies[0]['inputsAfter'], 5);
      expect(sentBodies[0].containsKey('includeInputs'), isFalse);
      expect(snap.inputsCursor, 7);
      expect(snap.inputs, hasLength(1));
      expect(snap.inputs!.first.id, 'input:7');

      final defaultSnap = await client.updates(ref: 'T-1', waitMs: 0);
      expect(sentBodies[1].containsKey('includeMessages'), isFalse);
      expect(sentBodies[1].containsKey('inputsAfter'), isFalse);
      expect(defaultSnap.inputsCursor, 7);

      final conv = await client.messages('T-1');
      expect(conv.assignee, const {
        'agent': 'claude_code',
        'profile': 'claude',
      });
    });

    test('isWebSocketConnected gates on channel.ready and flips false immediately on reset', () async {
      final readyCompleter = Completer<void>();
      final channel = _FakeWsChannel(ready: readyCompleter.future);
      var httpCalls = 0;
      final mockHttp = MockClient((_) async {
        httpCalls += 1;
        return http.Response(jsonEncode({'code': 0, 'items': const []}), 200);
      });
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok-alice',
        httpClient: mockHttp,
        wsConnector: (_) => channel,
        wsReconnectBaseDelay: const Duration(seconds: 10),
      );
      addTearDown(client.close);

      final states = <WebSocketConnectionState>[];
      final sub = client.webSocketStates.listen(states.add);
      addTearDown(sub.cancel);

      expect(client.isWebSocketConnected, isFalse);
      expect(client.webSocketState, WebSocketConnectionState.disconnected);

      final connectFuture = client.connectWebSocket();
      await pumpEventQueue();

      // Still waiting on channel.ready: must not claim connected, and RPCs use HTTP.
      expect(client.isWebSocketConnected, isFalse);
      expect(client.webSocketState, WebSocketConnectionState.connecting);
      await client.status();
      expect(httpCalls, 1);

      // Complete channel.ready: flips to connected.
      readyCompleter.complete();
      await connectFuture;
      await pumpEventQueue();
      expect(client.isWebSocketConnected, isTrue);
      expect(client.webSocketState, WebSocketConnectionState.connected);

      // Drop the socket: flips to false immediately and emits disconnected.
      await channel.close();
      await pumpEventQueue();
      expect(client.isWebSocketConnected, isFalse);
      expect(client.webSocketState, WebSocketConnectionState.disconnected);
      expect(
        states,
        equals([
          WebSocketConnectionState.connecting,
          WebSocketConnectionState.connected,
          WebSocketConnectionState.disconnected,
        ]),
      );
    });

    test('premature channel.ready rejection emits degraded and schedules backoff without overlapping timers', () async {
      var attempts = 0;
      final attemptTimes = <DateTime>[];
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok-alice',
        wsConnector: (_) {
          attempts += 1;
          attemptTimes.add(DateTime.now());
          return _FakeWsChannel(
            ready: Future<void>.error(Exception('upgrade rejected')),
          );
        },
        wsReconnectBaseDelay: const Duration(milliseconds: 30),
        wsReconnectMaxDelay: const Duration(milliseconds: 90),
        random: math.Random(42),
      );
      addTearDown(client.close);

      final states = <WebSocketConnectionState>[];
      final sub = client.webSocketStates.listen(states.add);
      addTearDown(sub.cancel);

      await client.connectWebSocket();
      expect(attempts, 1);
      expect(client.isWebSocketConnected, isFalse);
      expect(client.webSocketState, WebSocketConnectionState.degraded);

      // Calling connectWebSocket again while backoff is pending must not
      // trigger an immediate overlapping connect attempt.
      await client.connectWebSocket();
      await client.connectWebSocket();
      expect(attempts, 1);

      // Wait for at least two backoff retries to fire.
      await Future<void>.delayed(const Duration(milliseconds: 140));
      expect(attempts, greaterThanOrEqualTo(3));
      expect(client.isWebSocketConnected, isFalse);
      expect(client.webSocketState, WebSocketConnectionState.degraded);
      expect(states.first, WebSocketConnectionState.connecting);
      expect(states[1], WebSocketConnectionState.degraded);
    });

    test(
      'parses instruct, conversation stream, and roles + local profiles',
      () async {
        final ops = <String>[];
        final mockHttp = MockClient((req) async {
          final op = req.url.path.replaceFirst('/api/v1/', '');
          ops.add(op);
          if (op == 'instruct') {
            return http.Response(
              jsonEncode({
                'disposition': 'queued',
                'triggerId': 'gui:instruct:r-9',
              }),
              200,
            );
          }
          if (op == 'conversation') {
            return http.Response(
              jsonEncode({
                'items': [
                  {
                    'id': 1,
                    'speaker': 'person',
                    'author': 'alice',
                    'text': 'ship v0.6',
                    'at': 100,
                  },
                  {
                    'id': 2,
                    'speaker': 'role',
                    'author': 'coder',
                    'role': 'coder',
                    'ticketId': 'T-10',
                    'status': 'ready',
                    'text': 'Implemented feature.',
                    'at': 200,
                  },
                ],
                'cursor': 2,
              }),
              200,
            );
          }
          if (op == 'roles' || op == 'roles/save') {
            return http.Response(
              jsonEncode({
                'roles': [
                  {
                    'name': op == 'roles/save' ? 'researcher' : 'coder',
                    'avatar': '🧑‍💻',
                    'prompt': 'Build things cleanly.',
                    'model': {
                      'provider': {
                        'name': 'anthropic',
                        'kind': 'approved_saas',
                      },
                      'modelId': 'claude-opus-4',
                    },
                    'workers': ['claude-main'],
                    'collaboration': 'review',
                    'maxRework': 3,
                  },
                ],
                'profiles': [
                  {
                    'id': 'claude-main',
                    'agent': 'claude_code',
                    'provider': {'name': 'anthropic', 'kind': 'approved_saas'},
                    'satisfies': ['coder.high'],
                  },
                ],
              }),
              200,
              headers: const {
                'content-type': 'application/json; charset=utf-8',
              },
            );
          }
          return http.Response(jsonEncode({'error': 'not found'}), 404);
        });

        final client = SuperAgentClient(
          baseUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
          httpClient: mockHttp,
        );

        final ask = await client.instruct(
          text: 'ship v0.6',
          requestId: 'r-9',
          scope: 'acme/app',
        );
        expect(ask.triggerId, 'gui:instruct:r-9');
        expect(ask.disposition, 'queued');

        final conv = await client.conversation(after: 0, waitMs: 0);
        expect(conv.cursor, 2);
        expect(conv.items, hasLength(2));
        expect(conv.items[0].isPerson, isTrue);
        expect(conv.items[1].isRole, isTrue);
        expect(conv.items[1].role, 'coder');
        expect(conv.items[1].ticketId, 'T-10');

        final rolesRes = await client.roles();
        expect(rolesRes.roles.single.name, 'coder');
        expect(rolesRes.roles.single.avatar, '🧑‍💻');
        expect(rolesRes.roles.single.collaboration, 'review');
        expect(rolesRes.roles.single.maxRework, 3);
        expect(rolesRes.profiles.single.id, 'claude-main');
        expect(rolesRes.profiles.single.providerName, 'anthropic');

        final savedRes = await client.saveRole(
          const RoleView(
            name: 'researcher',
            prompt: 'Research cleanly.',
            providerKind: 'approved_saas',
            providerName: 'anthropic',
            modelId: 'claude-opus-4',
            workers: ['claude-main'],
            collaboration: 'solo',
          ),
        );
        expect(savedRes.roles.single.name, 'researcher');
        final delRes = await client.deleteRole('coder');
        expect(delRes.roles.single.name, 'researcher');

        expect(ops, [
          'instruct',
          'conversation',
          'roles',
          'roles/save',
          'roles/save',
        ]);
        await client.close();
      },
    );

    test('FleetProfileView serializes optional fields and client calls profiles/save', () async {
      final profile = FleetProfileView.fromJson({
        'id': 'pi-local',
        'agent': 'pi',
        'pi_provider': 'corp-llm',
        'provider': {'name': 'corp-llm', 'kind': 'private'},
        'model': 'corp-coder-70b',
        'satisfies': ['coder.high'],
        'capabilities': ['tools:write', 'network:git'],
        'bin': '/usr/local/bin/pi',
        'args': ['--verbose'],
      });
      expect(profile.piProvider, 'corp-llm');
      expect(profile.capabilities, ['tools:write', 'network:git']);
      expect(profile.bin, '/usr/local/bin/pi');
      expect(profile.args, ['--verbose']);
      expect(profile.toJson(), {
        'id': 'pi-local',
        'agent': 'pi',
        'provider': {'name': 'corp-llm', 'kind': 'private'},
        'satisfies': ['coder.high'],
        'capabilities': ['tools:write', 'network:git'],
        'model': 'corp-coder-70b',
        'bin': '/usr/local/bin/pi',
        'args': ['--verbose'],
        'piProvider': 'corp-llm',
      });

      final claude = FleetProfileView.fromJson({
        'id': 'claude-local',
        'agent': 'claude_code',
        'provider': {'name': 'anthropic', 'kind': 'approved_saas'},
        'permission_mode': 'acceptEdits',
        'satisfies': ['coder.high'],
      });
      expect(claude.permissionMode, 'acceptEdits');
      expect(claude.toJson()['permissionMode'], 'acceptEdits');

      final codex = FleetProfileView.fromJson({
        'id': 'codex-local',
        'agent': 'codex',
        'provider': {'name': 'openai', 'kind': 'approved_saas'},
        'sandboxPolicy': 'workspace-write',
        'satisfies': ['coder.high'],
      });
      expect(codex.sandboxPolicy, 'workspace-write');
      expect(codex.toJson()['sandboxPolicy'], 'workspace-write');

      final captured = <({String op, Map<String, dynamic> body})>[];
      final mockHttp = MockClient((req) async {
        final op = req.url.path.replaceFirst('/api/v1/', '');
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        captured.add((op: op, body: body));
        return http.Response(
          jsonEncode({
            'profiles': op == 'profiles/save' && body.containsKey('delete')
                ? []
                : [profile.toJson()],
            'roles': [],
          }),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok-alice',
        httpClient: mockHttp,
      );

      final saved = await client.saveProfile(profile, renameFrom: 'old-pi');
      expect(saved.profiles.single.id, 'pi-local');
      expect(captured[0].op, 'profiles/save');
      expect(captured[0].body['renameFrom'], 'old-pi');

      final deleted = await client.deleteProfile('pi-local');
      expect(deleted.profiles, isEmpty);
      expect(captured[1].op, 'profiles/save');
      expect(captured[1].body['delete'], 'pi-local');
      await client.close();
    });

    test('MainSessionModelView and client.mainSession / saveMainSessionModel round-trip', () async {
      const m = MainSessionModelView(
        provider: 'local-gateway',
        modelId: 'gemini-3-pro',
      );
      expect(m.fullId, 'local-gateway/gemini-3-pro');
      expect(m.toJson(), {
        'provider': 'local-gateway',
        'modelId': 'gemini-3-pro',
      });

      final captured = <({String op, Map<String, dynamic> body})>[];
      final mockHttp = MockClient((req) async {
        final op = req.url.path.replaceFirst('/api/v1/', '');
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        captured.add((op: op, body: body));
        return http.Response(
          jsonEncode({
            'model': {'provider': 'local-gateway', 'modelId': 'gemini-3-pro'},
            'configurable': true,
          }),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok-alice',
        httpClient: mockHttp,
      );

      final info = await client.mainSession();
      expect(info.configurable, isTrue);
      expect(info.model, m);

      final saved = await client.saveMainSessionModel(m);
      expect(saved.configurable, isTrue);
      expect(saved.model, m);
      expect(captured.map((c) => c.op), ['main-session', 'main-session/save']);
      expect(captured[1].body['model'], m.toJson());
      await client.close();
    });

    test('parses TicketSummary archived metadata and calls archive/unarchive endpoints', () async {
      final archivedSummary = TicketSummary.fromJson({
        'id': 'T-9',
        'shortName': 't-9',
        'title': 'Clean up old logs',
        'scope': 'acme/app',
        'phase': 'archived',
        'ended': {'reason': 'dropped'},
        'archived': {'by': 'system', 'at': 12345, 'reason': 'dropped'},
      });
      expect(archivedSummary.phase, TicketPhase.archived);
      expect(archivedSummary.endedReason, 'dropped');
      expect(archivedSummary.archivedBy, 'system');
      expect(archivedSummary.archivedAt, 12345);
      expect(archivedSummary.archivedReason, 'dropped');

      final captured = <({String op, Map<String, dynamic> body})>[];
      final mockHttp = MockClient((req) async {
        final op = req.url.path.replaceFirst('/api/v1/', '');
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        captured.add((op: op, body: body));
        return http.Response(jsonEncode({'ok': true}), 200);
      });
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok-alice',
        httpClient: mockHttp,
      );

      await client.archiveTicket(ticketId: 'T-9', reason: 'done');
      await client.unarchiveTicket(ticketId: 'T-9');

      expect(captured.length, 2);
      expect(captured[0].op, 'archive');
      expect(captured[0].body, {'ticketId': 'T-9', 'reason': 'done'});
      expect(captured[1].op, 'unarchive');
      expect(captured[1].body, {'ticketId': 'T-9'});
      await client.close();
    });

    test(
      'TicketUpdatesSnapshot.fromJson parses detail for eval_failed outcomes',
      () {
        final snap = TicketUpdatesSnapshot.fromJson({
          'outcome': 'eval_failed',
          'reason': 'model_error',
          'detail': '429: usage limit reached',
          'settled': true,
        });
        expect(snap.outcome, 'eval_failed');
        expect(snap.reason, 'model_error');
        expect(snap.detail, '429: usage limit reached');
        expect(snap.settled, isTrue);
      },
    );

    test('SuperAgentClient.conversation sends limit/before parameters and parses hasMore', () async {
      final requests = <Map<String, dynamic>>[];
      final mockHttp = MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        requests.add(body);
        if (body.containsKey('before')) {
          return http.Response(
            jsonEncode({
              'items': [
                {
                  'id': 4,
                  'speaker': 'person',
                  'author': 'alice',
                  'text': 'older turn',
                  'at': 40,
                },
              ],
              'cursor': 4,
              'hasMore': false,
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'items': [
              {
                'id': 5,
                'speaker': 'router',
                'author': 'router',
                'text': 'latest turn',
                'at': 50,
              },
            ],
            'cursor': 5,
            'hasMore': true,
            'remainingOlder': 42,
          }),
          200,
        );
      });

      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok-alice',
        httpClient: mockHttp,
      );

      final tail = await client.conversation(after: 0, limit: 30, waitMs: 0);
      expect(tail.hasMore, isTrue);
      expect(tail.remainingOlder, 42);
      expect(tail.cursor, 5);
      expect(tail.items.single.id, 5);
      expect(requests[0], {'after': 0, 'limit': 30, 'waitMs': 0});

      final older = await client.conversation(before: 5, limit: 20);
      expect(older.hasMore, isFalse);
      expect(older.remainingOlder, 0);
      expect(older.items.single.id, 4);
      expect(requests[1], {'before': 5, 'limit': 20, 'waitMs': 0});
      await client.close();
    });
  });

  group('Phase 6 P2 storage & layout persistence', () {
    test('ConnectionStorage isolates routerHistory per Hub URL and migrates legacy key', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);

      await storage.saveRouterHistory('http://127.0.0.1:7788', const [
        RouterChatEntry(
          requestId: 'r-hub-a',
          text: 'Task on Hub A',
          disposition: 'queued',
        ),
      ]);
      await storage.saveRouterHistory('http://127.0.0.1:8899', const [
        RouterChatEntry(
          requestId: 'r-hub-b',
          text: 'Task on Hub B',
          disposition: 'queued',
        ),
      ]);

      final a = storage.loadRouterHistory('http://127.0.0.1:7788');
      final b = storage.loadRouterHistory('http://127.0.0.1:8899');
      expect(a.map((e) => e.requestId), ['r-hub-a']);
      expect(b.map((e) => e.requestId), ['r-hub-b']);

      await prefs.setString(
        'superagent.router_history',
        jsonEncode({
          'hubUrl': 'http://legacy.local:7788',
          'entries': [
            const RouterChatEntry(
              requestId: 'r-legacy',
              text: 'Legacy task',
              disposition: 'queued',
            ).toJson(),
          ],
        }),
      );
      expect(
        storage
            .loadRouterHistory('http://legacy.local:7788')
            .map((e) => e.requestId),
        ['r-legacy'],
      );
    });

    test('ShellLayoutCubit defaults to system brightness and persists theme & sidebar state', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);

      final cubit = ShellLayoutCubit(storage: storage);
      expect(cubit.state.darkModeOverride, isNull);
      expect(cubit.state.isDarkFor(Brightness.dark), isTrue);
      expect(cubit.state.isDarkFor(Brightness.light), isFalse);
      expect(cubit.state.leftSidebarOpen, isTrue);

      cubit.toggleThemeMode(platformBrightness: Brightness.light);
      cubit.toggleLeftSidebar();
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.darkModeOverride, isTrue);
      expect(cubit.state.leftSidebarOpen, isFalse);
      await cubit.close();

      final restored = ShellLayoutCubit(storage: storage);
      expect(restored.state.darkModeOverride, isTrue);
      expect(restored.state.isDarkFor(Brightness.light), isTrue);
      expect(restored.state.leftSidebarOpen, isFalse);

      // Per-user isolation: alice folds, bob stays open, reload as alice starts folded.
      restored.setActiveUser('alice');
      restored.toggleLeftSidebar(); // true -> false? Wait: restored was false -> save explicit false for alice.
      if (restored.state.leftSidebarOpen) {
        restored.toggleLeftSidebar();
      }
      await Future<void>.delayed(Duration.zero);
      expect(restored.state.leftSidebarOpen, isFalse);
      restored.setActiveUser('bob');
      await Future<void>.delayed(Duration.zero);
      expect(restored.state.leftSidebarOpen, isTrue);
      restored.setActiveUser('alice');
      await Future<void>.delayed(Duration.zero);
      expect(restored.state.leftSidebarOpen, isFalse);
      await restored.close();

      final coldReload = ShellLayoutCubit(storage: storage);
      expect(coldReload.state.activeUserId, 'alice');
      expect(coldReload.state.leftSidebarOpen, isFalse);
      await coldReload.close();
    });

    test('MainSessionModelView, RoleView, and FleetProfileView roundtrip thinkingLevel and effort', () {
      final mainModel = MainSessionModelView.fromJson({
        'provider': 'local-gateway',
        'modelId': 'claude-sonnet-5-5',
        'thinking_level': 'high',
      });
      expect(mainModel.thinkingLevel, 'high');
      expect(mainModel.toJson(), {
        'provider': 'local-gateway',
        'modelId': 'claude-sonnet-5-5',
        'thinkingLevel': 'high',
      });

      final role = RoleView.fromJson({
        'name': 'coder',
        'prompt': 'Build things.',
        'model': {
          'provider': {'name': 'anthropic', 'kind': 'approved_saas'},
          'modelId': 'claude-opus-5-5',
        },
        'thinking_level': 'xhigh',
        'workers': ['claude-high'],
        'collaboration': 'review',
      });
      expect(role.thinkingLevel, 'xhigh');
      expect(role.toJson()['thinkingLevel'], 'xhigh');

      final profile = FleetProfileView.fromJson({
        'id': 'codex-1',
        'agent': 'codex',
        'provider': {'name': 'openai', 'kind': 'approved_saas'},
        'model': 'gpt-5.4',
        'effort': 'medium',
        'satisfies': ['coder.high'],
      });
      expect(profile.effort, 'medium');
      expect(profile.toJson()['effort'], 'medium');
    });

    test('SuperAgentClient.reply, reopen, and conversation forward optional `to` recipient filter', () async {
      final requests = <Map<String, dynamic>>[];
      final mockHttp = MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        requests.add(body);
        if (body['op'] == 'conversation') {
          return http.Response(
            jsonEncode({'items': const [], 'cursor': 0}),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'disposition': 'fanned_out',
            'triggerId': 'gui:reply:r1',
          }),
          200,
        );
      });
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok-alice',
        httpClient: mockHttp,
      );

      await client.reply(
        ticketId: 'T-1',
        text: 'direct worker msg',
        requestId: 'r-quiet',
        to: 'T-1',
      );
      await client.reopen(
        ticketId: 'T-1',
        text: 'main reopen',
        requestId: 'ro-main',
        to: 'main',
      );
      await client.conversation(after: 0, to: 'main');
      await client.conversation(after: 0);

      expect(requests[0]['to'], 'T-1');
      expect(requests[1]['to'], 'main');
      expect(requests[2]['to'], 'main');
      expect(requests[3].containsKey('to'), isFalse);
      await client.close();
    });
  });

  group('fs/read file preview contract', () {
    test('FsFilePreviewView.fromJson parses all fields and helpers', () {
      final preview = FsFilePreviewView.fromJson({
        'path': '/work/app/README.md',
        'name': 'README.md',
        'sizeBytes': 123,
        'mtimeMs': 1700000000000,
        'kind': 'text',
        'encoding': 'utf8',
        'content': '# Hi',
        'truncated': true,
      });
      expect(preview.path, '/work/app/README.md');
      expect(preview.sizeBytes, 123);
      expect(preview.isText, isTrue);
      expect(preview.isMarkdown, isTrue);
      expect(preview.isBinary, isFalse);
      expect(preview.truncated, isTrue);

      final img = FsFilePreviewView.fromJson({
        'path': '/x/pic.png',
        'name': 'pic.png',
        'kind': 'image',
        'encoding': 'base64',
        'mime': 'image/png',
        'content': 'aGk=',
      });
      expect(img.isImage, isTrue);
      expect(img.isMarkdown, isFalse);

      final bin = FsFilePreviewView.fromJson({
        'path': '/x/blob.bin',
        'name': 'blob.bin',
        'kind': 'binary',
      });
      expect(bin.isBinary, isTrue);
      expect(bin.content, isNull);
    });

    test(
      'SuperAgentClient.readFile posts fs/read and parses preview',
      () async {
        late http.Request captured;
        final mockHttp = MockClient((req) async {
          captured = req;
          if (req.url.path == '/api/v1/fs/read') {
            return http.Response(
              jsonEncode({
                'path': '/work/app/main.ts',
                'name': 'main.ts',
                'sizeBytes': 42,
                'mtimeMs': 5,
                'kind': 'text',
                'encoding': 'utf8',
                'content': 'export {}',
                'truncated': false,
              }),
              200,
            );
          }
          return http.Response(jsonEncode({'error': 'nope'}), 404);
        });
        final client = SuperAgentClient(
          baseUrl: 'http://127.0.0.1:7788',
          token: 'tok',
          httpClient: mockHttp,
        );
        final preview = await client.readFile(
          path: '/work/app/main.ts',
          maxBytes: 1024,
        );
        expect(preview.kind, 'text');
        expect(preview.content, 'export {}');
        expect(captured.method, 'POST');
        final body = jsonDecode(captured.body) as Map<String, dynamic>;
        expect(body['path'], '/work/app/main.ts');
        expect(body['maxBytes'], 1024);
        await client.close();
      },
    );

    test('SuperAgentClient.readFile surfaces hub errors', () async {
      final mockHttp = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'error': 'admin permission required to read custom paths',
          }),
          403,
        );
      });
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok',
        httpClient: mockHttp,
      );
      await expectLater(
        client.readFile(path: '/etc/passwd'),
        throwsA(
          isA<SuperAgentApiException>()
              .having((e) => e.status, 'status', 403)
              .having(
                (e) => e.message,
                'message',
                contains('admin permission'),
              ),
        ),
      );
      await client.close();
    });
  });

  group('terminal session contract', () {
    test('TerminalSessionView.fromJson parses fields', () {
      final v = TerminalSessionView.fromJson({
        'sessionId': 'term-1',
        'pid': 4242,
        'shell': '/bin/zsh',
        'cwd': '/work',
        'cols': 120,
        'rows': 40,
        'attached': true,
        'exited': false,
      });
      expect(v.sessionId, 'term-1');
      expect(v.pid, 4242);
      expect(v.cols, 120);
      expect(v.exited, isFalse);
      expect(v.exitCode, isNull);
    });

    test('createTerminalSession/listTerminalSessions/deleteTerminalSession hit the right ops', () async {
      final ops = <String>[];
      final mockHttp = MockClient((req) async {
        ops.add(req.url.path);
        if (req.url.path == '/api/v1/terminal/sessions/create') {
          return http.Response(
            jsonEncode({
              'sessionId': 'term-9',
              'pid': 1,
              'shell': '/bin/zsh',
              'cwd': '/work/x',
              'cols': 100,
              'rows': 30,
              'attached': false,
              'exited': false,
            }),
            200,
          );
        }
        if (req.url.path == '/api/v1/terminal/sessions/list') {
          return http.Response(jsonEncode({'sessions': []}), 200);
        }
        return http.Response(jsonEncode({'ok': true}), 200);
      });
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok',
        httpClient: mockHttp,
      );
      final created = await client.createTerminalSession(
        cwd: '/work/x',
        cols: 100,
        rows: 30,
      );
      expect(created.sessionId, 'term-9');
      expect(created.cwd, '/work/x');
      await client.listTerminalSessions();
      await client.deleteTerminalSession('term-9');
      expect(ops, contains('/api/v1/terminal/sessions/create'));
      expect(ops, contains('/api/v1/terminal/sessions/list'));
      expect(ops, contains('/api/v1/terminal/sessions/delete'));
      // WS uri carries token + sessionId.
      final uri = client.terminalWsUri('term-9');
      expect(uri.scheme, 'ws');
      expect(uri.path, '/api/v1/terminal/ws');
      expect(uri.queryParameters['sessionId'], 'term-9');
      expect(uri.queryParameters['token'], 'tok');
      await client.close();
    });

    test(
      'ConversationItemView parses taskCards and HubChangeEvent parses to',
      () {
        final item = ConversationItemView.fromJson({
          'id': 88,
          'speaker': 'router',
          'author': 'router',
          'to': 'main',
          'text': '刚刚完成了 2 项任务。',
          'at': 1700000000000,
          'taskCards': [
            {
              'ticketId': 'T-1',
              'title': 'Task 1',
              'phase': 'ended',
              'event': 'ready',
              'summary': 'Summary 1',
            },
            {
              'ticketId': 'T-2',
              'title': 'Task 2',
              'phase': 'person/review',
              'event': 'ready',
              'summary': 'Summary 2',
              'needsPerson': true,
            },
          ],
        });
        expect(item.taskCards.length, 2);
        expect(item.allTaskCards.length, 2);
        expect(item.taskCards[0].ticketId, 'T-1');
        expect(item.taskCards[1].needsPerson, isTrue);

        final ev = HubChangeEvent.fromJson({
          'kind': 'conversation',
          'planId': 12,
          'to': 'plan:12',
        });
        expect(ev.kind, 'conversation');
        expect(ev.planId, 12);
        expect(ev.to, 'plan:12');
      },
    );

    test(
      'QuestionCardMeta parses multi-question items, options, and answers',
      () {
        final card = QuestionCardMeta.fromJson({
          'questionId': 'Q-1234',
          'callerKind': 'role',
          'role': 'coder',
          'ticketId': 'T-42',
          'title': '发布确认',
          'status': 'answered',
          'answeredBy': 'alice',
          'answeredAt': 1700000010000,
          'createdAt': 1700000000000,
          'questions': [
            {
              'id': 'env',
              'prompt': '选择环境',
              'multiSelect': true,
              'options': [
                {'key': ' staging ', 'label': ' 预发 ', 'description': ' 测试集群 '},
                {'key': 'staging', 'label': '重复'},
                {'key': '   '},
                {'key': 'prod', 'label': '生产'},
              ],
            },
            {'id': 'note', 'prompt': '补充说明', 'freeTextPlaceholder': '可选备注'},
          ],
          'answers': [
            {
              'questionId': 'env',
              'selectedKeys': ['staging', 'prod'],
              'text': '先灰度',
            },
          ],
        });
        expect(card.questionId, 'Q-1234');
        expect(card.isAnswered, isTrue);
        expect(card.questions.length, 2);
        expect(card.questions[0].multiSelect, isTrue);
        expect(card.questions[0].options, const [
          QuestionOptionMeta(key: 'staging', label: '预发', description: '测试集群'),
          QuestionOptionMeta(key: 'prod', label: '生产'),
        ]);
        expect(card.questions[1].freeTextPlaceholder, '可选备注');
        expect(card.answers, const [
          QuestionAnswerMeta(
            questionId: 'env',
            selectedKeys: ['staging', 'prod'],
            text: '先灰度',
          ),
        ]);
        expect(card.answers.first.toJson(), {
          'questionId': 'env',
          'selectedKeys': ['staging', 'prod'],
          'text': '先灰度',
        });
        expect(card.targetKind, 'human');
        expect(card.isAgentTargeted, isFalse);
        expect(card.declineReason, isNull);
      },
    );

    test('QuestionCardMeta parses an agent-targeted question and its decline reason', () {
      final card = QuestionCardMeta.fromJson({
        'questionId': 'Q-agent',
        'callerKind': 'plan',
        'targetKind': 'router',
        'planId': 21,
        'title': '拆分计划',
        'status': 'declined',
        'declineReason': '  这个要人来拍板  ',
        'questions': [
          {
            'id': 'split',
            'prompt': '要不要拆成两个计划？',
            'options': [
              {'key': 'yes', 'label': '拆'},
            ],
          },
        ],
      });
      expect(card.targetKind, 'router');
      expect(card.isAgentTargeted, isTrue);
      expect(card.isDeclined, isTrue);
      expect(card.isPending, isFalse);
      expect(card.declineReason, '这个要人来拍板');
      expect(card.answers, isEmpty);
    });

    test('QuestionCardMeta parses context markdown and deduplicates relatedTicketIds', () {
      final card = QuestionCardMeta.fromJson({
        'questionId': 'Q-ctx',
        'callerKind': 'plan',
        'planId': 9,
        'title': '是否按桥接层方案开工',
        'context': '  ## 方案\n\n- 回退 MR!5\n- iOS 桥接透传  ',
        'relatedTicketIds': [' T-1 ', '', 'T-2', 'T-1'],
        'questions': [
          {'id': 'q1', 'prompt': '是否开工？'},
        ],
      });
      expect(card.context, '## 方案\n\n- 回退 MR!5\n- iOS 桥接透传');
      expect(card.relatedTicketIds, const ['T-1', 'T-2']);
      final copied = card.copyWith(status: 'answered');
      expect(copied.context, card.context);
      expect(copied.relatedTicketIds, card.relatedTicketIds);
    });

    test(
      'SuperAgentClient.answerQuestion and dismissQuestion call Hub API',
      () async {
        final seenOps = <String>[];
        final seenBodies = <Map<String, dynamic>>[];
        final mockHttp = MockClient((request) async {
          seenOps.add(request.url.path);
          seenBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          final isAnswer = request.url.path.endsWith('/questions/answer');
          return http.Response(
            jsonEncode({
              'question': {
                'questionId': 'Q-abc',
                'callerKind': 'router',
                'status': isAnswer ? 'answered' : 'dismissed',
                'questions': [
                  {'id': 'q1', 'prompt': '继续吗？'},
                ],
                if (isAnswer)
                  'answers': [
                    {
                      'questionId': 'q1',
                      'selectedKeys': ['A'],
                    },
                  ],
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        });
        final client = SuperAgentClient(
          baseUrl: 'http://127.0.0.1:9999',
          token: 'tok',
          httpClient: mockHttp,
        );
        final answered = await client.answerQuestion(
          questionId: 'Q-abc',
          answers: const [
            QuestionAnswerMeta(questionId: 'q1', selectedKeys: ['A']),
          ],
        );
        expect(answered.isAnswered, isTrue);
        final dismissed = await client.dismissQuestion('Q-abc');
        expect(dismissed.isDismissed, isTrue);
        expect(seenOps, [
          '/api/v1/questions/answer',
          '/api/v1/questions/dismiss',
        ]);
        expect(seenBodies[0]['questionId'], 'Q-abc');
        expect((seenBodies[0]['answers'] as List).first['selectedKeys'], ['A']);
        expect(seenBodies[1]['questionId'], 'Q-abc');
      },
    );

    test(
      'Memory models and SuperAgentClient memories RPCs parse & serialize',
      () async {
        final seenOps = <String>[];
        final seenBodies = <Map<String, dynamic>>[];
        final mockHttp = MockClient((request) async {
          seenOps.add(request.url.path);
          final body = request.body.isEmpty
              ? <String, dynamic>{}
              : jsonDecode(request.body) as Map<String, dynamic>;
          seenBodies.add(body);
          if (request.url.path.endsWith('/memories')) {
            return http.Response(
              jsonEncode({
                'memories': [
                  {
                    'id': 11,
                    'horizon': 'short',
                    'scopeKind': 'plan',
                    'scopeId': '5',
                    'trust': 'note',
                    'key': 'verify.device',
                    'abstract': '真机 iPhone 16 Plus',
                    'status': 'active',
                    'sourceKind': 'agent',
                    'promotionProposal': {
                      'targetScopeKind': 'project',
                      'targetScopeId': 'acme/ios',
                      'key': 'verify.device',
                      'abstract': '项目统一真机 iPhone 16 Plus',
                      'reason': '跨计划通用',
                      'proposedBy': 'planner',
                      'proposedAt': 1000,
                    },
                    'createdBy': 'planner',
                    'createdAt': 900,
                    'updatedAt': 1000,
                  },
                ],
                'standardKeys': [
                  {
                    'key': 'verify.device',
                    'domain': 'verify',
                    'label': '验证设备',
                    'description': '真机策略',
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.url.path.endsWith('/memories/save') ||
              request.url.path.endsWith('/memories/dismiss-promotion')) {
            return http.Response(
              jsonEncode({
                'memory': {
                  'id': 12,
                  'horizon': 'long',
                  'scopeKind': 'project',
                  'scopeId': 'acme/ios',
                  'trust': 'confirmed',
                  'key': 'git.push_policy',
                  'abstract': '仅本地提交',
                  'status': 'active',
                  'sourceKind': 'human',
                  'createdBy': 'alice',
                  'createdAt': 1000,
                  'updatedAt': 1000,
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.url.path.endsWith('/memories/promote')) {
            return http.Response(
              jsonEncode({
                'source': {
                  'id': 11,
                  'horizon': 'short',
                  'scopeKind': 'plan',
                  'scopeId': '5',
                  'trust': 'note',
                  'key': 'verify.device',
                  'abstract': '真机',
                  'status': 'promoted',
                  'promotedToId': 13,
                },
                'promoted': {
                  'id': 13,
                  'horizon': 'long',
                  'scopeKind': 'project',
                  'scopeId': 'acme/ios',
                  'trust': 'confirmed',
                  'key': 'verify.device',
                  'abstract': '项目统一真机 iPhone 16 Plus',
                  'status': 'active',
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.url.path.endsWith('/memories/delete')) {
            return http.Response(
              jsonEncode({'deleted': true, 'id': 12}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response(
            jsonEncode({
              'question': {
                'questionId': 'Q-rem',
                'callerKind': 'router',
                'status': 'answered',
                'questions': [
                  {'id': 'q1', 'prompt': 'push?'},
                ],
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final ev = HubChangeEvent.fromJson({'kind': 'memory', 'memoryId': 11});
        expect(ev.memoryId, 11);

        final client = SuperAgentClient(
          baseUrl: 'http://127.0.0.1:9999',
          token: 'tok',
          httpClient: mockHttp,
        );
        final listRes = await client.memories(includeArchived: true);
        expect(listRes.memories.single.hasPendingPromotion, isTrue);
        expect(
          listRes.memories.single.promotionProposal?.targetScopeTag,
          'project:acme/ios',
        );
        expect(listRes.standardKeys.single.key, 'verify.device');

        final saved = await client.saveMemory(
          scopeKind: 'project',
          scopeId: 'acme/ios',
          key: 'git.push_policy',
          abstractText: '仅本地提交',
        );
        expect(saved.isConfirmed, isTrue);

        final promoted = await client.promoteMemory(id: 11);
        expect(promoted.source.status, 'promoted');
        expect(promoted.promoted.scopeKind, 'project');

        await client.dismissMemoryPromotion(11);
        await client.deleteMemory(12);
        await client.answerQuestion(
          questionId: 'Q-rem',
          answers: const [
            QuestionAnswerMeta(questionId: 'q1', selectedKeys: ['A']),
          ],
          remember: const QuestionRememberOption(
            scopeKind: 'global',
            key: 'git.push_policy',
          ),
        );
        expect(seenOps, [
          '/api/v1/memories',
          '/api/v1/memories/save',
          '/api/v1/memories/promote',
          '/api/v1/memories/dismiss-promotion',
          '/api/v1/memories/delete',
          '/api/v1/questions/answer',
        ]);
        expect(seenBodies.last['remember'], {
          'scopeKind': 'global',
          'key': 'git.push_policy',
        });
      },
    );

    test('parses and serializes IntegrationView, Watch, Wakeup, RoleView.mcpServers, and CronJobView.target', () {
      final intg = IntegrationView.fromJson({
        'id': 'gitlab-mock',
        'kind': 'mcp',
        'name': 'GitLab Mock',
        'enabled': true,
        'settings': {
          'transport': 'stdio',
          'command': 'node',
          'args': ['server.mjs'],
          'accessMode': 'read_only',
        },
        'secretStatus': {
          'env.GITLAB_TOKEN': {'configured': true, 'hint': 'glpat-…908'},
        },
        'status': {
          'state': 'connected',
          'toolCount': 2,
          'tools': [
            {
              'name': 'get_merge_request',
              'description': 'Read MR',
              'readOnlyHint': true,
            },
          ],
        },
      });
      expect(intg.isMcp, isTrue);
      expect(intg.accessMode, 'read_only');
      expect(intg.secretStatus['env.GITLAB_TOKEN']?.configured, isTrue);
      expect(intg.secretStatus['env.GITLAB_TOKEN']?.hint, 'glpat-…908');
      expect(intg.status.tools.single.name, 'get_merge_request');
      expect(intg.toSaveJson()['id'], 'gitlab-mock');

      final watch = ExternalWatchView.fromJson({
        'id': 'wch_1',
        'ownerKind': 'plan',
        'ownerId': '15',
        'integrationId': 'gitlab-mock',
        'mode': 'mcp_poll',
        'label': 'MR908 merged',
        'triggerMode': 'once',
        'status': 'active',
        'intervalSec': 30,
      });
      expect(watch.ownerKind, 'plan');
      expect(watch.label, 'MR908 merged');

      final wakeup = ScheduledWakeupView.fromJson({
        'id': 'wake_1',
        'ownerKind': 'plan',
        'ownerId': '15',
        'wakeKey': 'mr908-check',
        'about': 'Re-check MR908',
        'wakeAt': 1700000000000,
        'status': 'pending',
        'autoChainCount': 1,
      });
      expect(wakeup.wakeKey, 'mr908-check');
      expect(wakeup.autoChainCount, 1);

      final role = RoleView.fromJson({
        'name': 'lead',
        'prompt': 'Lead',
        'model': {
          'provider': {'name': 'anthropic', 'kind': 'approved_saas'},
          'modelId': 'claude-sonnet-5-5',
        },
        'workers': <String>[],
        'mcpServers': ['GitLab-Mock'],
        'collaboration': 'solo',
      });
      expect(role.mcpServers, ['gitlab-mock']);
      expect(role.toJson()['mcpServers'], ['gitlab-mock']);

      final cron = CronJobView.fromJson({
        'job': 'mr908-cron',
        'enabled': true,
        'every_ms': 60000,
        'target': {'kind': 'plan', 'planId': 15},
      });
      expect(cron.targetKind, 'plan');
      expect(cron.targetPlanId, 15);
      expect(cron.toJson()['target'], {'kind': 'plan', 'planId': 15});

      final plugin = IntegrationView.fromJson({
        'id': 'slack-ext',
        'kind': 'plugin',
        'name': 'Slack Bot',
        'enabled': true,
        'settings': {
          'command': '/opt/homebrew/bin/node',
          'display': {'label': 'Slack 团队'},
        },
        'status': {
          'state': 'error',
          'circuitOpen': true,
          'lastError': 'circuit_open: sustained flood',
          'pluginMeta': {
            'name': 'slack-ext',
            'version': '2.0.0',
            'sourceName': 'slack',
            'humanChannel': true,
            'display': {
              'label': 'Slack',
              'avatar': 'lucide:message-square',
              'accentColor': '#4A154B',
            },
            'capabilities': {
              'channel': {'inbound': true, 'outbound': true},
              'notices': true,
            },
          },
        },
      });
      expect(plugin.isPlugin, isTrue);
      expect(plugin.status.circuitOpen, isTrue);
      expect(plugin.pluginSourceName, 'slack');
      expect(plugin.effectiveDisplay?.label, 'Slack 团队');
      expect(plugin.effectiveDisplay?.avatar, 'lucide:message-square');
      expect(plugin.effectiveDisplay?.accentColor, '#4A154B');
      expect(plugin.status.pluginMeta?.supportsChannel, isTrue);
      expect(plugin.status.pluginMeta?.supportsNotices, isTrue);

      final manifest = InstalledPluginView.fromJson({
        'id': 'mail-bridge',
        'name': 'Mail Bridge',
        'version': '1.0.0',
        'sourceName': 'mailbridge',
        'humanChannel': false,
        'display': {
          'label': '邮件桥',
          'avatar': 'lucide:mail',
          'accentColor': '#FC6D26',
        },
        'entry': {
          'command': '/opt/homebrew/bin/node',
          'args': ['/tmp/index.mjs'],
        },
        'capabilities': {'notices': true},
        'configSchema': [
          {
            'key': 'imapHost',
            'label': 'IMAP Host',
            'type': 'string',
            'required': true,
          },
          {
            'key': 'imapPassword',
            'label': 'IMAP Password',
            'type': 'secret',
            'required': true,
          },
        ],
        'dir': '/tmp/mail-bridge',
      });
      expect(manifest.id, 'mail-bridge');
      expect(manifest.configSchema, hasLength(2));
      expect(manifest.configSchema[1].type, 'secret');

      // personSourceIsHuman honors explicit metadata & defaults automation sources to false
      expect(personSourceIsHuman('gui'), isTrue);
      expect(personSourceIsHuman('lark'), isTrue);
      expect(personSourceIsHuman('slack'), isTrue);
      expect(personSourceIsHuman('cron'), isFalse);
      expect(personSourceIsHuman('webhook'), isFalse);
      expect(personSourceIsHuman('internal'), isFalse);
      expect(
        personSourceIsHuman(
          'mailbridge',
          meta: const SourceDisplayMeta(
            source: 'mailbridge',
            humanChannel: false,
          ),
        ),
        isFalse,
      );
    });

    test('switchStyle maintains clear track and thumb contrast in dark and light themes', () {
      final darkSwitch = systemCjkDarkDesktopTheme.switchColors;
      final darkOff = darkSwitch.offTrack;
      final darkOn = darkSwitch.onTrack;
      final darkThumbOff = darkSwitch.thumbColor;
      final darkThumbOn = darkSwitch.thumbColor;

      expect(darkOff, isNot(equals(AppVisualTokens.dark.elevated)));
      expect(darkOff, isNot(equals(AppVisualTokens.dark.card)));
      expect(darkOff, isNot(equals(AppVisualTokens.dark.canvas)));
      expect(darkOff, isNot(equals(darkThumbOff)));
      expect(darkOn, isNot(equals(darkThumbOn)));
      expect(darkOn, isNot(equals(darkOff)));

      final lightSwitch = systemCjkLightDesktopTheme.switchColors;
      final lightOff = lightSwitch.offTrack;
      final lightOn = lightSwitch.onTrack;
      final lightThumbOff = lightSwitch.thumbColor;
      final lightThumbOn = lightSwitch.thumbColor;

      expect(lightOff, isNot(equals(AppVisualTokens.light.elevated)));
      expect(lightOff, isNot(equals(lightThumbOff)));
      expect(lightOn, isNot(equals(lightThumbOn)));
      expect(lightOn, isNot(equals(lightOff)));
    });

    test('formatHubError localizes HTTP 403 responses into Chinese by structured code', () {
      expect(
        formatHubError(
          const SuperAgentApiException(
            403,
            'access to sensitive or credential files is blocked',
            {'code': 'SENSITIVE_FILE_BLOCKED'},
          ),
        ),
        contains('安全策略限制'),
      );
      expect(
        formatHubError(
          const SuperAgentApiException(
            403,
            'admin permission required to browse custom paths',
            {'code': 'CUSTOM_PATH_FORBIDDEN'},
          ),
        ),
        contains('仅管理员可访问'),
      );
      expect(
        formatHubError(
          const SuperAgentApiException(403, 'permission denied', {
            'code': 'PERMISSION_DENIED',
          }),
        ),
        contains('系统文件权限'),
      );
      expect(
        formatHubError(
          const SuperAgentApiException(
            403,
            'admin required for diagnostic snapshot',
          ),
        ),
        'admin required for diagnostic snapshot',
      );
      expect(
        formatHubError(const SuperAgentApiException(403, 'forbidden')),
        contains('无权访问'),
      );
      expect(
        formatHubError(const SuperAgentApiException(403, '   ')),
        contains('无权访问'),
      );
    });

    test('formatHubError localizes WebSocket, JSON, ticket conflict, and unmatched 502/503/409 errors into plain Chinese', () {
      // Structured transport codes
      expect(
        formatHubError(
          const SuperAgentApiException(503, 'WebSocket disconnected', {
            'code': 'WS_DISCONNECTED',
          }),
        ),
        allOf(contains('实时连接已断开'), isNot(contains('WebSocket'))),
      );
      expect(
        formatHubError(
          const SuperAgentApiException(503, 'WebSocket not connected', {
            'code': 'WS_NOT_CONNECTED',
          }),
        ),
        allOf(contains('尚未建立实时连接'), isNot(contains('WebSocket'))),
      );
      expect(
        formatHubError(
          const SuperAgentApiException(502, 'invalid JSON response', {
            'code': 'INVALID_JSON_RESPONSE',
          }),
        ),
        allOf(contains('无法解析的响应'), isNot(contains('invalid JSON'))),
      );

      // Legacy message-only transport errors
      expect(
        formatHubError(
          const SuperAgentApiException(503, 'WebSocket disconnected'),
        ),
        allOf(contains('实时连接已断开'), isNot(contains('WebSocket'))),
      );
      expect(
        formatHubError(
          const SuperAgentApiException(503, 'WebSocket not connected'),
        ),
        allOf(contains('尚未建立实时连接'), isNot(contains('WebSocket'))),
      );
      expect(
        formatHubError(
          const SuperAgentApiException(502, 'invalid JSON response'),
        ),
        allOf(contains('无法解析的响应'), isNot(contains('invalid JSON'))),
      );

      // Structured and legacy HTTP 409 ticket lifecycle conflicts
      expect(
        formatHubError(
          const SuperAgentApiException(
            409,
            'that ticket is still open; use superagent reply',
            {'code': 'TICKET_ALREADY_OPEN'},
          ),
        ),
        allOf(
          contains('仍处于进行中'),
          contains('补充回复'),
          isNot(contains('superagent reply')),
        ),
      );
      expect(
        formatHubError(
          const SuperAgentApiException(
            409,
            'that ticket is still open; use superagent reply',
          ),
        ),
        allOf(contains('仍处于进行中'), isNot(contains('superagent reply'))),
      );
      expect(
        formatHubError(
          const SuperAgentApiException(409, 'that ticket has already ended', {
            'code': 'TICKET_ALREADY_ENDED',
          }),
        ),
        contains('已结束'),
      );
      expect(
        formatHubError(
          const SuperAgentApiException(
            409,
            'that ticket is already running or queued',
            {'code': 'TICKET_BUSY'},
          ),
        ),
        contains('正在执行或排队中'),
      );

      // Unmatched 502, 503, and 409 responses
      expect(
        formatHubError(const SuperAgentApiException(502, 'Bad Gateway')),
        allOf(contains('502'), contains('响应异常')),
      );
      expect(
        formatHubError(
          const SuperAgentApiException(503, 'Service Unavailable'),
        ),
        allOf(contains('503'), contains('暂不可用')),
      );
      expect(
        formatHubError(const SuperAgentApiException(409, 'conflict')),
        allOf(contains('409'), contains('操作冲突')),
      );
      // Preserves custom Chinese 409 messages
      expect(
        formatHubError(const SuperAgentApiException(409, '该角色仍有关联工单，暂无法删除')),
        '该角色仍有关联工单，暂无法删除',
      );
    });

    test('ui_labels formatters localize enums and fall back safely', () {
      expect(reviewVerdictLabel('approve'), '审核通过');
      expect(reviewVerdictLabel('changes'), '需修改');
      expect(reviewVerdictLabel('future_verdict'), 'future_verdict');

      expect(
        formatSecondaryReviewVerdict('SecurityReviewer', 'approve'),
        'SecurityReviewer：审核通过',
      );
      expect(
        formatSecondaryReviewVerdict('QaReviewer', 'changes'),
        'QaReviewer：需修改',
      );

      expect(hookEventLabel('plan.completed'), '计划验收通过');
      expect(hookEventLabel('plan.cancelled'), '计划取消');
      expect(hookEventLabel('plan.future'), 'plan.future');

      expect(watchModeLabel('mcp_poll'), '定时轮询');
      expect(watchModeLabel('webhook'), '实时推送');
      expect(watchModeLabel('custom_mode'), 'custom_mode');

      expect(watchOwnerKindLabel('plan'), '计划');
      expect(watchOwnerKindLabel('ticket'), '工单');
      expect(watchOwnerKindLabel('user'), '用户');
      expect(watchOwnerKindLabel('role'), '角色');
      expect(watchOwnerKindLabel('unknown_owner'), 'unknown_owner');
      expect(formatWatchOwnerTarget('plan', '42'), '计划 42');
      expect(formatWatchOwnerTarget('ticket', 'T-1'), '工单 T-1');
      expect(formatWatchOwnerTarget('plan', '  '), '计划');

      expect(memorySourceKindLabel('human'), '人工录入');
      expect(memorySourceKindLabel('question'), '问答沉淀');
      expect(memorySourceKindLabel('agent'), '智能体总结');
      expect(memorySourceKindLabel('decision_log'), '历史定论');
      expect(memorySourceKindLabel('future_source'), 'future_source');

      expect(executorAgentLabel('claude_code'), 'Claude Code');
      expect(executorAgentLabel('codex'), 'Codex CLI');
      expect(executorAgentLabel('pi'), 'pi Agent');
      expect(executorAgentLabel('future_agent'), 'future_agent');

      expect(executorProviderKindLabel('approved_saas'), '受信任云端 SaaS');
      expect(executorProviderKindLabel('private'), '私有部署');
      expect(executorProviderKindLabel('local'), '本机模型');
      expect(executorProviderKindLabel('any'), '任意服务');
      expect(executorProviderKindLabel('future_kind'), 'future_kind');
    });

    test('SuperAgentClient.planDetail sends includeArtifactBodies: false by default and parses summary artifacts', () async {
      final seenBodies = <Map<String, dynamic>>[];
      final mockHttp = MockClient((request) async {
        expect(request.url.path, '/api/v1/plans/detail');
        seenBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response(
          jsonEncode({
            'plan': {
              'id': 7,
              'slug': 'summary-mode-plan',
              'title': 'Summary Mode Plan',
              'summary': 'Short summary',
              'bodyMarkdown': '# Full Plan Doc',
              'completionSummary': '# Completion Summary',
              'status': 'completed',
              'statusCode': 3,
              'version': 1,
              'createdAt': 1000,
              'updatedAt': 2000,
              'artifacts': [
                {
                  'reportId': -7,
                  'ticketId': 'plan:summary-mode-plan',
                  'assignmentId': 'plan:7:v1',
                  'status': 'completed',
                  'kind': 'plan_doc',
                  'title': '计划文档 · Summary Mode Plan (v1)',
                  'hasBody': true,
                  'links': [],
                  'at': 2000,
                },
                {
                  'reportId': 42,
                  'ticketId': 'T-42',
                  'assignmentId': 'A-42',
                  'status': 'ready',
                  'kind': 'report',
                  'title': 'Execution Report',
                  'hasBody': true,
                  'links': [],
                  'at': 2001,
                },
              ],
              'stepReports': [
                {
                  'reportId': 43,
                  'ticketId': 'T-42',
                  'assignmentId': 'A-41',
                  'status': 'blocked',
                  'kind': 'handoff',
                  'title': 'Blocked Step Report',
                  'hasBody': true,
                  'links': [],
                  'at': 1999,
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:9999',
        token: 'tok',
        httpClient: mockHttp,
      );

      final detail = await client.planDetail(7);
      expect(seenBodies.length, 1);
      expect(seenBodies[0]['planId'], 7);
      expect(seenBodies[0]['includeArtifactBodies'], isFalse);
      expect(detail.artifacts.length, 2);
      expect(detail.artifacts[0].body, isNull);
      expect(detail.artifacts[0].hasBody, isTrue);
      expect(detail.artifacts[1].body, isNull);
      expect(detail.artifacts[1].hasBody, isTrue);
      expect(detail.stepReports.length, 1);
      expect(detail.stepReports[0].body, isNull);
      expect(detail.stepReports[0].hasBody, isTrue);

      await client.planDetail('summary-mode-plan', includeArtifactBodies: true);
      expect(seenBodies.length, 2);
      expect(seenBodies[1]['slug'], 'summary-mode-plan');
      expect(seenBodies[1]['includeArtifactBodies'], isTrue);
    });

    test('deliverables forwards optional planId alongside reportId and includeBody', () async {
      final seenBodies = <Map<String, dynamic>>[];
      final mockHttp = MockClient((req) async {
        expect(req.url.path, '/api/v1/deliverables');
        seenBodies.add(jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response(
          jsonEncode({
            'deliverables': [
              {
                'reportId': -1000005,
                'ticketId': 'plan:p1',
                'assignmentId': 'plan_artifact:5',
                'status': 'ready',
                'kind': 'pr',
                'title': 'Plan 1 Curated PR',
                'body': 'Plan 1 curated body',
                'hasBody': true,
                'curated': true,
                'planId': 7,
                'links': [],
                'at': 2000,
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:9999',
        token: 'tok',
        httpClient: mockHttp,
      );

      final items = await client.deliverables(
        reportId: -1000005,
        planId: 7,
        includeBody: true,
        limit: 1,
      );
      expect(seenBodies.length, 1);
      expect(seenBodies[0]['reportId'], -1000005);
      expect(seenBodies[0]['planId'], 7);
      expect(seenBodies[0]['includeBody'], isTrue);
      expect(seenBodies[0]['limit'], 1);
      expect(items.single.body, 'Plan 1 curated body');
    });

    test(
      'writeFile posts fs/write with expectedMtimeMs and optional force',
      () async {
        final seenBodies = <Map<String, dynamic>>[];
        final mockHttp = MockClient((req) async {
          expect(req.method, 'POST');
          expect(req.url.path, '/api/v1/fs/write');
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          seenBodies.add(body);
          return http.Response(
            jsonEncode({
              'path': body['path'],
              'sizeBytes': (body['content'] as String).length,
              'mtimeMs': 1700000005000,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        });
        final client = SuperAgentClient(
          baseUrl: 'http://127.0.0.1:9999',
          token: 'tok',
          httpClient: mockHttp,
        );

        final res1 = await client.writeFile(
          path: '/repo/app/README.md',
          content: 'updated',
          expectedMtimeMs: 1700000001000,
        );
        expect(seenBodies[0]['path'], '/repo/app/README.md');
        expect(seenBodies[0]['content'], 'updated');
        expect(seenBodies[0]['expectedMtimeMs'], 1700000001000);
        expect(seenBodies[0].containsKey('force'), isFalse);
        expect(res1.path, '/repo/app/README.md');
        expect(res1.sizeBytes, 7);
        expect(res1.mtimeMs, 1700000005000);

        await client.writeFile(
          path: '/repo/app/README.md',
          content: 'forced',
          expectedMtimeMs: 1700000001000,
          force: true,
        );
        expect(seenBodies[1]['force'], isTrue);
      },
    );
  });

  group('Native superagent:// URL scheme manifests', () {
    test('macOS Info.plist registers CFBundleURLTypes for superagent://', () {
      final plist = File('macos/Runner/Info.plist').readAsStringSync();
      expect(plist, contains('<key>CFBundleURLTypes</key>'));
      expect(plist, contains('<string>dev.superagent.superagent</string>'));
      expect(plist, contains('<string>superagent</string>'));
    });

    test('iOS Info.plist registers CFBundleURLTypes for superagent://', () {
      final plist = File('ios/Runner/Info.plist').readAsStringSync();
      expect(plist, contains('<key>CFBundleURLTypes</key>'));
      expect(plist, contains('<string>dev.superagent.superagent</string>'));
      expect(plist, contains('<string>superagent</string>'));
    });

    test('AndroidManifest.xml registers ACTION_VIEW intent filter for superagent://', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(manifest, contains('android.intent.action.VIEW'));
      expect(manifest, contains('android.intent.category.DEFAULT'));
      expect(manifest, contains('android.intent.category.BROWSABLE'));
      expect(manifest, contains('android:scheme="superagent"'));
    });
  });
}
