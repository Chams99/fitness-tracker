import 'package:drift/native.dart';
import 'package:fitness_tracker/app/providers.dart';
import 'package:fitness_tracker/core/database/database.dart'
    show TrackerDatabase;
import 'package:fitness_tracker/core/database/tracker_repository.dart';
import 'package:fitness_tracker/main.dart';
import 'package:fitness_tracker/shared/domain/training.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final _now = DateTime(2026, 11, 27, 12);

class _FailingLogRepository extends TrackerRepository {
  _FailingLogRepository()
    : super(TrackerDatabase(NativeDatabase.memory()), now: () => _now);

  @override
  Future<void> log(List<EntryDraft> drafts) async {
    throw const TrackerException('Local storage was unavailable.');
  }
}

Future<void> _pumpApp(
  WidgetTester tester,
  TrackerRepository repository, {
  double width = 402,
  double height = 874,
  double textScale = 1,
  double bottomInset = 0,
  DateTime Function()? now,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  tester.view.viewInsets = FakeViewPadding(bottom: bottomInset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewInsets);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        repositoryProvider.overrideWithValue(repository),
        nowProvider.overrideWithValue(now ?? (() => _now)),
      ],
      child: const FitnessApp(),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _clean(WidgetTester tester, TrackerRepository repository) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  await repository.close();
}

Finder _visibleText(String text) => find.text(text).hitTestable();

Future<void> _tapText(WidgetTester tester, String text) async {
  await tester.tap(_visibleText(text).first);
  await tester.pumpAndSettle();
}

Future<void> _startLive(WidgetTester tester) =>
    _tapText(tester, 'Start live workout');

Future<void> _selectExercise(WidgetTester tester, String exercise) =>
    _tapText(tester, exercise);

void main() {
  testWidgets('regular logging remains separate from live workout', (
    tester,
  ) async {
    final repository = TrackerRepository(
      TrackerDatabase(NativeDatabase.memory()),
      now: () => _now,
    );
    final exercise = await repository.createExercise(
      'Squats',
      Measurement.repetitions,
      trackSets: true,
    );
    try {
      await _pumpApp(tester, repository);
      await tester.tap(find.bySemanticsLabel('Add entry'));
      await tester.pumpAndSettle();
      await _selectExercise(tester, exercise.name);
      expect(find.text('Rest timer'), findsNothing);
      await tester.enterText(find.byType(TextFormField).first, '12');
      await _tapText(tester, 'Save 1 set');
      expect((await repository.snapshot()).entries.single.latest, 12);
      expect(tester.takeException(), isNull);
    } finally {
      await _clean(tester, repository);
    }
  });

  testWidgets('live workout fits compact keyboard and large text layouts', (
    tester,
  ) async {
    final repository = TrackerRepository(
      TrackerDatabase(NativeDatabase.memory()),
      now: () => _now,
    );
    final exercise = await repository.createExercise(
      'Long press workout',
      Measurement.repetitions,
      trackSets: true,
    );
    try {
      await _pumpApp(
        tester,
        repository,
        width: 320,
        height: 844,
        textScale: 1.5,
      );
      await _startLive(tester);
      await _selectExercise(tester, exercise.name);
      expect(find.text('Live workout'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).first, '12');
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pump();
      expect(tester.takeException(), isNull);
      tester.view.viewInsets = const FakeViewPadding();
      await tester.pump();
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -260));
      await tester.pumpAndSettle();
      final complete = find.byType(FilledButton).first;
      await tester.ensureVisible(complete);
      await tester.tap(complete);
      await tester.pumpAndSettle();
      expect(find.text('Completed'), findsOneWidget);
      final review = find.textContaining('Review').first;
      expect(review, findsOneWidget);
      await tester.tap(review, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('Finish workout'), findsOneWidget);
      await _tapText(tester, 'Finish workout');
      expect((await repository.snapshot()).entries.single.latest, 12);
      expect(tester.takeException(), isNull);
    } finally {
      await _clean(tester, repository);
    }
  });

  testWidgets('live rest timer validates, enables in place, and expires', (
    tester,
  ) async {
    var clock = _now;
    final repository = TrackerRepository(
      TrackerDatabase(NativeDatabase.memory()),
      now: () => clock,
    );
    final exercise = await repository.createExercise(
      'Timed squats',
      Measurement.repetitions,
      trackSets: true,
    );
    try {
      await _pumpApp(tester, repository, now: () => clock);
      await _startLive(tester);
      await _selectExercise(tester, exercise.name);
      final switchTile = find.ancestor(
        of: find.text('Rest timer'),
        matching: find.byType(SwitchListTile),
      );
      expect(switchTile, findsOneWidget);
      await tester.tap(switchTile);
      await tester.pumpAndSettle();
      await _tapText(tester, 'Complete set');
      expect(find.textContaining('Enter'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).first, '10');
      await _tapText(tester, 'Complete set');
      expect(find.text('Rest'), findsOneWidget);
      expect(find.text('Up next'), findsOneWidget);
      expect(find.text('Start rest'), findsNothing);

      for (var i = 0; i < 6; i++) {
        await _tapText(tester, '−15 sec');
      }
      clock = clock.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Rest complete'), findsOneWidget);
      expect(find.text('Continue to next set'), findsOneWidget);
      expect(find.text('Done'), findsNothing);
      await tester.pump(const Duration(milliseconds: 1200));
      expect(find.text('Continue to next set'), findsNothing);
    } finally {
      await _clean(tester, repository);
    }
  });

  testWidgets('live workout completes sets and resumes from Overview', (
    tester,
  ) async {
    final repository = TrackerRepository(
      TrackerDatabase(NativeDatabase.memory()),
      now: () => _now,
    );
    final exercise = await repository.createExercise(
      'Squats',
      Measurement.repetitions,
      trackSets: true,
    );
    try {
      await _pumpApp(tester, repository);
      await tester.pumpAndSettle();
      await _startLive(tester);
      await _selectExercise(tester, exercise.name);
      expect(find.text('Live workout'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).first, '12');
      await _tapText(tester, 'Complete set');
      expect(find.text('Completed'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Resume live workout'), findsOneWidget);
      await _tapText(tester, 'Resume live workout');
      expect(find.text('Live workout'), findsOneWidget);
      expect(find.text('Completed'), findsOneWidget);
      expect((await repository.snapshot()).entries, isEmpty);
    } finally {
      await _clean(tester, repository);
    }
  });

  testWidgets('live rest timer is opt-in, adjustable, and skippable', (
    tester,
  ) async {
    final repository = TrackerRepository(
      TrackerDatabase(NativeDatabase.memory()),
      now: () => _now,
    );
    final exercise = await repository.createExercise(
      'Squats',
      Measurement.repetitions,
      trackSets: true,
    );
    try {
      await _pumpApp(tester, repository);
      await tester.pumpAndSettle();
      await _startLive(tester);
      await _selectExercise(tester, exercise.name);
      final restSwitch = find.ancestor(
        of: find.text('Rest timer'),
        matching: find.byType(SwitchListTile),
      );
      expect(restSwitch, findsOneWidget);
      if (!tester.widget<SwitchListTile>(restSwitch).value) {
        await tester.tap(restSwitch);
        await tester.pumpAndSettle();
      }
      await tester.enterText(find.byType(TextFormField).first, '10');
      await _tapText(tester, 'Complete set');
      expect(find.text('Rest'), findsOneWidget);
      await _tapText(tester, '+15 sec');
      expect(find.text('Rest'), findsOneWidget);
      await _tapText(tester, '−15 sec');
      expect(find.text('Rest'), findsOneWidget);
      final stopRest = find.text('Skip rest');
      final stopLabel = stopRest.evaluate().isEmpty
          ? find.text('Done')
          : stopRest;
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -180));
      await tester.pumpAndSettle();
      await tester.ensureVisible(stopLabel);
      await tester.tap(stopLabel);
      await tester.pumpAndSettle();
      expect(find.text('Skip rest'), findsNothing);
      expect((await repository.snapshot()).entries, isEmpty);
    } finally {
      await _clean(tester, repository);
    }
  });

  testWidgets('finish saves only completed sets and skips incomplete input', (
    tester,
  ) async {
    final repository = TrackerRepository(
      TrackerDatabase(NativeDatabase.memory()),
      now: () => _now,
    );
    final exercise = await repository.createExercise(
      'Squats',
      Measurement.repetitions,
      trackSets: true,
    );
    try {
      await _pumpApp(tester, repository);
      await _startLive(tester);
      await _selectExercise(tester, exercise.name);
      await tester.enterText(find.byType(TextFormField).first, '14');
      await _tapText(tester, 'Complete set');
      await _tapText(tester, 'Add next set');
      await tester.enterText(find.byType(TextFormField).first, '19');
      await _tapText(tester, 'Review workout');
      expect(find.text('Finish workout'), findsWidgets);
      await _tapText(tester, 'Finish workout');
      expect(find.text('Skip incomplete sets?'), findsOneWidget);
      await tester.tap(find.text('Finish workout').last);
      await tester.pumpAndSettle();
      final saved = (await repository.snapshot()).entries.single;
      expect(saved.sets, hasLength(1));
      expect(saved.sets.single.value, 14);
      expect(tester.takeException(), isNull);
    } finally {
      await _clean(tester, repository);
    }
  });

  testWidgets('live write failure leaves the dedicated draft editable', (
    tester,
  ) async {
    final repository = _FailingLogRepository();
    final exercise = await repository.createExercise(
      'Squats',
      Measurement.repetitions,
      trackSets: true,
    );
    try {
      await _pumpApp(tester, repository);
      await _startLive(tester);
      await _selectExercise(tester, exercise.name);
      await tester.enterText(find.byType(TextFormField).first, '21');
      await _tapText(tester, 'Complete set');
      await _tapText(tester, 'Review workout');
      await _tapText(tester, 'Finish workout');
      expect(find.text('Local storage was unavailable.'), findsOneWidget);
      expect((await repository.snapshot()).entries, isEmpty);
      expect(find.textContaining('1 completed'), findsOneWidget);
      expect(find.text('Live workout'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await _clean(tester, repository);
    }
  });
}
