import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app/app.dart';
import 'core/config/app_defaults.dart';
import 'core/local_hub/local_hub_supervisor.dart';
import 'core/storage/connection_storage.dart';
import 'core/timezone/iana_timezone.dart';
import 'features/connect/state/connection_bloc.dart';
import 'features/main_session/state/main_session_bloc.dart';
import 'features/tickets/state/ticket_board_cubit.dart';
import 'features/tickets/state/ticket_detail_bloc.dart';

// Kept alive for the app lifetime so Flutter Web populates <flt-semantics-host>
// immediately on load (WCAG 2.2 SC 4.1.2 & SC 1.3.1).
// ignore: unused_element
SemanticsHandle? _webSemanticsHandle;

/// Enables the Flutter Web semantic tree when running on Web.
@visibleForTesting
SemanticsHandle? ensureWebSemanticsIfNeeded({bool isWeb = kIsWeb}) {
  if (!isWeb) {
    return null;
  }
  return SemanticsBinding.instance.ensureSemantics();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  ensureTimezoneDatabaseInitialized();
  _webSemanticsHandle ??= ensureWebSemanticsIfNeeded();
  final prefs = await SharedPreferences.getInstance();
  final storage = ConnectionStorage(prefs);
  final connectionBloc = ConnectionBloc(
    storage: storage,
    localHubSupervisor: createDefaultLocalHubSupervisor(),
    healthCheckInterval: AppDefaults.defaultHealthCheckInterval,
  );
  const pollInterval = AppDefaults.defaultPollInterval;
  const connectedPollInterval = AppDefaults.defaultConnectedPollInterval;
  final board = TicketBoardCubit(connection: connectionBloc);
  final detail = TicketDetailBloc(
    connection: connectionBloc,
    board: board,
    pollInterval: pollInterval,
    connectedPollInterval: connectedPollInterval,
  );
  final mainSession = MainSessionBloc(
    connection: connectionBloc,
    board: board,
    detail: detail,
    pollInterval: pollInterval,
    connectedPollInterval: connectedPollInterval,
  );
  connectionBloc.add(const ConnectionBootstrapped());

  runApp(
    SuperAgentGuiApp(
      connectionBloc: connectionBloc,
      ticketBoardCubit: board,
      ticketDetailBloc: detail,
      mainSessionBloc: mainSession,
      plansPollInterval: pollInterval,
      plansConnectedPollInterval: connectedPollInterval,
    ),
  );
}
