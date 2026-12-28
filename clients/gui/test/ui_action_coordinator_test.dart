import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/ui_action_coordinator.dart';

void main() {
  Future<BuildContext> pumpCoordinatorHost(
    WidgetTester tester,
    ShellLayoutCubit layoutCubit,
  ) async {
    late BuildContext capturedContext;
    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider<ShellLayoutCubit>.value(
          value: layoutCubit,
          child: Builder(
            builder: (context) {
              capturedContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    return capturedContext;
  }

  UiActionEvent navigateAction(String? section) => UiActionEvent(
    actionId: 'act-nav',
    kind: 'navigate',
    payload: section == null ? const {} : {'section': section},
    at: 1,
  );

  testWidgets(
    'navigate maps legacy welcome (including surrounding whitespace) to workbench',
    (tester) async {
      final layoutCubit = ShellLayoutCubit();
      addTearDown(layoutCubit.close);
      final context = await pumpCoordinatorHost(tester, layoutCubit);

      layoutCubit.selectSection(NavSection.work);
      expect(layoutCubit.state.section, NavSection.work);

      UiActionCoordinator.dispatch(
        context,
        navigateAction('welcome'),
        sizeClass: WindowSizeClass.expanded,
      );
      expect(layoutCubit.state.section, NavSection.workbench);

      layoutCubit.openWork(mode: 'plans');
      UiActionCoordinator.dispatch(
        context,
        navigateAction('  welcome  '),
        sizeClass: WindowSizeClass.expanded,
      );
      expect(layoutCubit.state.section, NavSection.workbench);
    },
  );

  testWidgets('navigate keeps legacy integrations alias mapped to plugins', (
    tester,
  ) async {
    final layoutCubit = ShellLayoutCubit();
    addTearDown(layoutCubit.close);
    final context = await pumpCoordinatorHost(tester, layoutCubit);

    layoutCubit.selectSection(NavSection.work);
    UiActionCoordinator.dispatch(
      context,
      navigateAction('integrations'),
      sizeClass: WindowSizeClass.expanded,
    );
    expect(layoutCubit.state.section, NavSection.plugins);
  });

  testWidgets('navigate ignores unknown and empty sections without crashing', (
    tester,
  ) async {
    final layoutCubit = ShellLayoutCubit();
    addTearDown(layoutCubit.close);
    final context = await pumpCoordinatorHost(tester, layoutCubit);

    layoutCubit.selectSection(NavSection.work);

    for (final raw in [null, '', '   ', 'unknown_section']) {
      UiActionCoordinator.dispatch(
        context,
        navigateAction(raw),
        sizeClass: WindowSizeClass.expanded,
      );
      expect(layoutCubit.state.section, NavSection.work);
    }
  });
}
