import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/database/tracker_repository.dart';
import '../../shared/domain/training.dart';
import '../../shared/widgets/exercise_icon.dart';
import '../../shared/widgets/draft_sheet.dart';
import '../../shared/widgets/ui.dart';
import '../exercises/exercise_library.dart';

Future<void> showLiveWorkout(
  BuildContext context, {
  LiveWorkoutSession? session,
}) => Navigator.of(context).push<void>(
  platformPageRoute(
    context,
    (_) => LiveWorkoutPage(session: session ?? LiveWorkoutSession()),
  ),
);

final liveWorkoutProvider =
    NotifierProvider<LiveWorkoutSessionNotifier, LiveWorkoutSession>(
      LiveWorkoutSessionNotifier.new,
    );

class LiveWorkoutSessionNotifier extends Notifier<LiveWorkoutSession> {
  @override
  LiveWorkoutSession build() {
    final session = LiveWorkoutSession(
      day: CalendarDay.fromDate(ref.read(nowProvider)()),
    );
    void changed() => state = state;
    session.addListener(changed);
    ref.onDispose(() => session.removeListener(changed));
    return session;
  }

  @override
  bool updateShouldNotify(
    LiveWorkoutSession previous,
    LiveWorkoutSession next,
  ) => true;
}

class LiveWorkoutSession extends ChangeNotifier {
  LiveWorkoutSession({
    CalendarDay? day,
    Iterable<Exercise> exercises = const [],
  }) : day = day ?? CalendarDay.fromDate(DateTime.now()) {
    for (final exercise in exercises) {
      addExercise(exercise, notify: false);
    }
  }

  CalendarDay day;
  final groups = <LiveWorkoutExercise>[];
  int activeGroup = 0;
  bool saving = false;
  String? error;
  DateTime? restDeadline;
  int restDuration = 90;
  bool restEnabled = false;
  bool restExpiredAnnounced = false;

  LiveWorkoutExercise? get current =>
      groups.isEmpty ? null : groups[activeGroup.clamp(0, groups.length - 1)];
  int get completedCount => groups.fold(
    0,
    (sum, group) => sum + group.sets.where((set) => set.completed).length,
  );
  bool get hasCompleted => completedCount > 0;

  void changed() => notifyListeners();
  bool get hasLiveWorkout => groups.isNotEmpty;

  void reset() {
    groups.clear();
    activeGroup = 0;
    saving = false;
    error = null;
    restDeadline = null;
    restDuration = 90;
    restExpiredAnnounced = false;
    notifyListeners();
  }

  void addExercise(Exercise exercise, {bool notify = true}) {
    if (groups.any((group) => group.exercise.id == exercise.id)) return;
    groups.add(LiveWorkoutExercise(exercise));
    activeGroup = groups.length - 1;
    if (notify) notifyListeners();
  }

  void removeExercise(LiveWorkoutExercise group) {
    final index = groups.indexOf(group);
    if (index < 0) return;
    groups.removeAt(index);
    activeGroup = groups.isEmpty ? 0 : activeGroup.clamp(0, groups.length - 1);
    notifyListeners();
  }

  void selectExercise(int index) {
    if (index < 0 || index >= groups.length) return;
    activeGroup = index;
    notifyListeners();
  }

  void addSet() {
    current?.sets.add(LiveWorkoutSet());
    notifyListeners();
  }

  void completeCurrent() {
    final group = current;
    if (group == null) return;
    final set = group.active;
    set.completed = true;
    final next = group.sets.indexOf(set) + 1;
    if (next < group.sets.length) {
      group.activeIndex = next;
    } else {
      group.sets.add(LiveWorkoutSet());
      group.activeIndex = next;
    }
    notifyListeners();
  }
}

class LiveWorkoutExercise {
  LiveWorkoutExercise(this.exercise);
  final Exercise exercise;
  final sets = <LiveWorkoutSet>[LiveWorkoutSet()];
  int activeIndex = 0;
  String notes = '';
  LiveWorkoutSet get active => sets[activeIndex.clamp(0, sets.length - 1)];
}

class LiveWorkoutSet {
  String first = '', second = '';
  bool completed = false;
}

class LiveWorkoutPage extends ConsumerStatefulWidget {
  const LiveWorkoutPage({required this.session, super.key});
  final LiveWorkoutSession session;

  @override
  ConsumerState<LiveWorkoutPage> createState() => _LiveWorkoutPageState();
}

class _LiveWorkoutPageState extends ConsumerState<LiveWorkoutPage> {
  final _search = TextEditingController();
  final _rest = ValueNotifier<int?>(null);
  final _first = <LiveWorkoutSet, TextEditingController>{};
  final _second = <LiveWorkoutSet, TextEditingController>{};
  Timer? _restTimer;
  DateTime? _restDeadline;
  int _restDuration = 90;
  ProviderSubscription<AsyncValue<bool>>? _restPreference;
  bool _choosing = true;
  bool _reviewing = false;

  LiveWorkoutSession get session => widget.session;

  @override
  void initState() {
    super.initState();
    session.addListener(_changed);
    _choosing = session.groups.isEmpty;
    _restDuration = session.restDuration;
    session.restEnabled = ref.read(restTimerEnabledProvider).value ?? false;
    _restPreference = ref.listenManual(restTimerEnabledProvider, (_, next) {
      if (next.value == null) return;
      session.restEnabled = next.value!;
      if (!session.restEnabled) _stopRest();
      if (mounted) setState(() {});
    });
    _resumeRestTimer();
  }

  @override
  void dispose() {
    session.removeListener(_changed);
    _restPreference?.close();
    _restTimer?.cancel();
    _rest.dispose();
    _search.dispose();
    for (final controller in [..._first.values, ..._second.values]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  TextEditingController _controller(
    LiveWorkoutSet set,
    Map<LiveWorkoutSet, TextEditingController> cache,
    String value,
  ) => cache.putIfAbsent(set, () => TextEditingController(text: value));

  int? _value(LiveWorkoutSet set, Measurement measurement) {
    if (measurement == Measurement.duration) {
      final minutes = set.first.trim().isEmpty ? 0 : int.tryParse(set.first);
      final seconds = set.second.trim().isEmpty ? 0 : int.tryParse(set.second);
      if (minutes == null || seconds == null || seconds < 0 || seconds > 59) {
        return null;
      }
      final value = minutes * 60 + seconds;
      return value <= maxSetValue ? value : null;
    }
    return parseExerciseValue(set.first, measurement);
  }

  String? _errorFor(LiveWorkoutSet set, Measurement measurement) {
    final value = _value(set, measurement);
    if (exerciseValueError(value, measurement) != null) {
      return measurement == Measurement.duration
          ? 'Enter a valid duration.'
          : exerciseValueError(value, measurement);
    }
    if (measurement.needsReps &&
        exerciseValueError(
              int.tryParse(set.second.trim()),
              Measurement.repetitions,
            ) !=
            null) {
      return 'Enter a valid number of reps.';
    }
    return null;
  }

  void _complete() {
    final group = session.current;
    if (group == null) return;
    final set = group.active;
    final error = _errorFor(set, group.exercise.measurement);
    if (error != null ||
        (set.first.trim().isEmpty &&
            group.exercise.measurement != Measurement.duration)) {
      session.error = error ?? 'Enter a result before completing the set.';
      session.changed();
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    session.error = null;
    session.completeCurrent();
    if (session.restEnabled) _startRest();
  }

  void _startRest() {
    if (!session.restEnabled) return;
    final now = ref.read(nowProvider)();
    _restDeadline = now.add(Duration(seconds: _restDuration));
    session.restDuration = _restDuration;
    session.restDeadline = _restDeadline;
    session.restExpiredAnnounced = false;
    _rest.value = _restDuration;
    _restTimer?.cancel();
    _restTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final remaining = _restDeadline!.difference(ref.read(nowProvider)());
      _rest.value = (remaining.inMilliseconds / 1000).ceil().clamp(0, 3600);
      if (remaining <= Duration.zero) {
        _restTimer?.cancel();
        _announceRestComplete();
      }
    });
  }

  void _resumeRestTimer() {
    final deadline = session.restDeadline;
    if (deadline == null) return;
    _restDeadline = deadline;
    final remaining = deadline.difference(ref.read(nowProvider)());
    _rest.value = (remaining.inMilliseconds / 1000).ceil().clamp(0, 3600);
    if (remaining <= Duration.zero) {
      _announceRestComplete();
      return;
    }
    _restTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final left = deadline.difference(ref.read(nowProvider)());
      _rest.value = (left.inMilliseconds / 1000).ceil().clamp(0, 3600);
      if (left <= Duration.zero) {
        _restTimer?.cancel();
        _announceRestComplete();
      }
    });
  }

  void _announceRestComplete() {
    if (!mounted || session.restExpiredAnnounced) return;
    session.restExpiredAnnounced = true;
    announce(context, 'Rest complete');
    final haptics =
        ref.read(preferencesProvider).value?.haptics ??
        defaultPreferences.haptics;
    if (haptics) unawaited(ref.read(feedbackProvider).saved());
    Future<void>.delayed(const Duration(milliseconds: 1200), () {
      if (mounted && _rest.value == 0) _stopRest();
    });
  }

  void _setRestEnabled(bool enabled) {
    session.restEnabled = enabled;
    if (!enabled) _stopRest();
    setState(() {});
  }

  void _adjustRest(int seconds) {
    final deadline = _restDeadline;
    if (deadline == null) return;
    final now = ref.read(nowProvider)();
    final bounded = (deadline.difference(now).inSeconds + seconds).clamp(
      1,
      3600,
    );
    _restDuration = bounded;
    _restDeadline = now.add(Duration(seconds: bounded));
    session.restDuration = bounded;
    session.restDeadline = _restDeadline;
    _rest.value = bounded;
  }

  void _stopRest() {
    FocusManager.instance.primaryFocus?.unfocus();
    _restTimer?.cancel();
    _restDeadline = null;
    session.restDeadline = null;
    _rest.value = null;
  }

  Future<void> _chooseRest() async {
    final value = await showModalBottomSheet<int>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final seconds in [60, 90, 120, 180, 300])
              ListTile(
                title: Text(clockValue(seconds)),
                onTap: () => Navigator.pop(context, seconds),
              ),
          ],
        ),
      ),
    );
    if (mounted && value != null) setState(() => _restDuration = value);
  }

  Future<void> _createExercise() async {
    Exercise? created;
    await Navigator.of(context).push<void>(
      platformPageRoute(
        context,
        (_) => ExerciseEditor.inSheet(
          onCreated: (exercise) {
            created = exercise;
            Navigator.pop(context);
          },
          layout:
              ({
                required bool Function() dirty,
                required bool Function() busy,
                required Widget child,
                required Widget footer,
              }) => SheetLayout(
                title: 'New exercise',
                closeLabel: 'Cancel exercise',
                close: busy()
                    ? null
                    : () async {
                        if (dirty()) {
                          final discard = await confirmAction(
                            context,
                            title: 'Discard changes?',
                            message: 'Your unsaved exercise will be lost.',
                            label: 'Discard',
                            destructive: true,
                          );
                          if (!discard || !mounted) return;
                        }
                        Navigator.pop(context);
                      },
                footer: footer,
                child: child,
              ),
        ),
      ),
    );
    if (!mounted || created == null) return;
    session.addExercise(created!);
    setState(() {
      _choosing = false;
      _search.clear();
    });
  }

  Widget _restStage(LiveWorkoutExercise group, int seconds) {
    final next = group.activeIndex + 1;
    final nextLabel = 'Set $next · ${group.exercise.name}';
    final complete = seconds == 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Rest', style: context.type.headlineSmall),
        const SizedBox(height: Space.sm),
        Text(
          complete ? 'Rest complete' : clockValue(seconds),
          style: context.type.displaySmall,
        ),
        const SizedBox(height: Space.sm),
        Text(
          complete ? 'Ready for the next set' : 'Up next',
          style: context.type.titleMedium,
        ),
        Text(nextLabel, style: context.type.bodyMedium),
        const SizedBox(height: Space.md),
        FilledButton.icon(
          onPressed: _stopRest,
          icon: Icon(
            complete ? LucideIcons.arrowRight : LucideIcons.skipForward,
          ),
          label: Text(complete ? 'Continue to next set' : 'Skip rest'),
        ),
        Wrap(
          spacing: Space.sm,
          children: [
            QuietButton('−15 sec', () => _adjustRest(-15)),
            QuietButton('+15 sec', () => _adjustRest(15)),
            QuietButton(
              'Duration ${clockValue(_restDuration)}',
              _chooseRest,
              icon: LucideIcons.timer,
            ),
          ],
        ),
      ],
    );
  }

  Widget _reviewSummary() {
    final incomplete = session.groups
        .expand((group) => group.sets)
        .where(
          (set) =>
              !set.completed &&
              (set.first.trim().isNotEmpty || set.second.trim().isNotEmpty),
        )
        .length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Review workout', style: context.type.headlineSmall),
        const SizedBox(height: Space.sm),
        Text(
          '${session.completedCount} completed ${session.completedCount == 1 ? 'set' : 'sets'} will be saved.',
        ),
        if (incomplete > 0) ...[
          const SizedBox(height: Space.xs),
          Text(
            '$incomplete incomplete ${incomplete == 1 ? 'set' : 'sets'} will be skipped.',
            style: TextStyle(color: context.colors.muted),
          ),
        ],
        if (session.error != null) ...[
          const SizedBox(height: Space.md),
          FormProblem(session.error),
        ],
      ],
    );
  }

  Future<void> _finish() async {
    if (!session.hasCompleted || session.saving) return;
    final hasIncomplete = session.groups.any(
      (group) => group.sets.any(
        (set) =>
            !set.completed &&
            (set.first.trim().isNotEmpty || set.second.trim().isNotEmpty),
      ),
    );
    if (!_reviewing) {
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() => _reviewing = true);
      return;
    }
    if (hasIncomplete) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Skip incomplete sets?'),
          content: const Text('Only completed sets will be saved.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep editing'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Finish workout'),
            ),
          ],
        ),
      );
      if (!mounted || discard != true) return;
    }
    setState(() => session.saving = true);
    try {
      await ref.read(actionsProvider).log([
        for (final group in session.groups)
          if (group.sets.any((set) => set.completed))
            EntryDraft(
              exerciseId: group.exercise.id,
              day: session.day,
              notes: group.notes,
              sets: [
                for (final set in group.sets)
                  if (set.completed)
                    (
                      id: null,
                      value: _value(set, group.exercise.measurement)!,
                      reps: group.exercise.measurement.needsReps
                          ? int.parse(set.second.trim())
                          : null,
                    ),
              ],
            ),
      ]);
      session.reset();
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        session.error = describeError(
          error,
          fallback: 'Couldn’t save your workout. Your draft is still here.',
        );
        session.saving = false;
        session.changed();
      }
    }
  }

  Widget _picker() {
    final catalog = ref.watch(catalogProvider);
    return AsyncPanel(
      catalog,
      loadingLabel: 'Loading exercises',
      loading: const SkeletonRows(),
      retry: () => ref.invalidate(catalogProvider),
      builder: (items) {
        final query = normalizeName(_search.text);
        final excluded = session.groups.map((g) => g.exercise.id).toSet();
        final matches = items.where(
          (item) =>
              !item.exercise.archived &&
              !excluded.contains(item.exercise.id) &&
              normalizeName(item.exercise.name).contains(query),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _search,
              decoration: const InputDecoration(labelText: 'Search exercises'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: Space.sm),
            if (matches.isEmpty)
              QuietButton(
                'Create exercise',
                _createExercise,
                icon: LucideIcons.plus,
              ),
            for (final item in matches)
              RowLink(
                title: item.exercise.name,
                subtitle: item.exercise.measurement.label,
                leading: ExerciseIcon(item.exercise.name),
                onTap: () {
                  session.addExercise(item.exercise);
                  setState(() {
                    _choosing = false;
                    _search.clear();
                  });
                },
              ),
          ],
        );
      },
    );
  }

  Widget _previousSetContext(LiveWorkoutExercise group) {
    final filter = (
      exerciseId: group.exercise.id,
      day: session.day,
      excludingEntryId: null,
    );
    final previous = ref.watch(previousSetProvider(filter));
    return AsyncPanel<PreviousSet?>(
      previous,
      loadingLabel: 'Loading previous set',
      loading: const SkeletonRows(count: 1),
      retry: () => ref.invalidate(previousSetProvider(filter)),
      builder: (value) {
        if (value == null) {
          return RowLink(
            title: 'Previous',
            subtitle: 'No earlier set',
            leading: Icon(
              LucideIcons.history,
              size: 20,
              color: context.colors.muted,
            ),
            showChevron: false,
          );
        }
        return RowLink(
          title: 'Previous',
          subtitle:
              '${fullDay(value.day)} · ${measure(value.value, group.exercise.measurement, ref.watch(durationProvider), reps: value.reps)}',
          leading: Icon(
            LucideIcons.copy,
            size: 20,
            color: context.colors.muted,
          ),
          detail: 'Copy',
          detailStyle: context.type.labelLarge?.copyWith(
            color: context.colors.green,
          ),
          showChevron: false,
          onTap: session.saving
              ? null
              : () {
                  final set = group.active;
                  if (group.exercise.measurement == Measurement.duration) {
                    set.first = '${value.value ~/ 60}';
                    set.second = (value.value % 60).toString().padLeft(2, '0');
                  } else {
                    set.first = measureValue(
                      value.value,
                      group.exercise.measurement,
                      DurationStyle.seconds,
                    );
                    if (group.exercise.measurement.needsReps) {
                      set.second = value.reps?.toString() ?? '';
                    }
                  }
                  _controller(set, _first, set.first).text = set.first;
                  _controller(set, _second, set.second).text = set.second;
                  session.error = null;
                  session.changed();
                },
        );
      },
    );
  }

  Widget _activeSet(LiveWorkoutExercise group) {
    final set = group.active;
    final measurement = group.exercise.measurement;
    final first = _controller(set, _first, set.first);
    final second = _controller(set, _second, set.second);
    Widget field(
      String label,
      TextEditingController controller, {
      bool decimal = false,
    }) {
      return LargeNumberField(
        label: label,
        controller: controller,
        enabled: !set.completed && !session.saving,
        decimal: decimal,
        onChanged: (value) {
          if (identical(controller, first)) set.first = value;
          if (identical(controller, second)) set.second = value;
          session.error = null;
          setState(() {});
        },
      );
    }

    Widget fields(bool compact) {
      if (!measurement.needsReps && measurement != Measurement.duration) {
        return field(
          measurement.usesWeight ? 'kg' : 'Reps',
          first,
          decimal: measurement.usesWeight,
        );
      }
      final separator = Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 0 : Space.xs,
          vertical: compact ? Space.xs : 0,
        ),
        child: Text(measurement == Measurement.duration ? ':' : '×'),
      );
      final firstField = field(
        measurement == Measurement.duration ? 'Minutes' : 'kg',
        first,
        decimal: measurement != Measurement.duration,
      );
      final secondField = field(
        measurement == Measurement.duration ? 'Seconds' : 'Reps',
        second,
      );
      if (compact) {
        return Column(children: [firstField, separator, secondField]);
      }
      return Row(
        children: [
          Expanded(child: firstField),
          separator,
          Expanded(child: secondField),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Set ${group.activeIndex + 1}', style: context.type.titleMedium),
        const SizedBox(height: Space.sm),
        LayoutBuilder(
          builder: (context, constraints) => fields(
            constraints.maxWidth < 360 ||
                MediaQuery.textScalerOf(context).scale(1) > 1.3,
          ),
        ),
        if (session.error != null)
          FormProblem(session.error)
        else if (set.completed)
          Text('Completed', style: context.type.bodySmall),
        const SizedBox(height: Space.sm),
        if (!set.completed)
          FilledButton.icon(
            onPressed: _complete,
            icon: const Icon(LucideIcons.check),
            label: const Text('Complete set'),
          )
        else
          QuietButton('Undo complete set', () {
            set.completed = false;
            session.changed();
          }, icon: LucideIcons.rotateCcw),
      ],
    );
  }

  Widget _restPanel() => ValueListenableBuilder<int?>(
    valueListenable: _rest,
    builder: (context, seconds, _) {
      final controls = <Widget>[
        if (seconds == null) ...[
          QuietButton(
            'Rest ${clockValue(_restDuration)}',
            _chooseRest,
            icon: LucideIcons.timer,
          ),
          if (session.restEnabled) QuietButton('Start rest', _startRest),
        ] else ...[
          Text(seconds == 0 ? 'Rest complete' : 'Rest ${clockValue(seconds)}'),
          if (session.restEnabled) QuietButton('Start rest', _startRest),
          QuietButton('−15 sec', () => _adjustRest(-15)),
          QuietButton('+15 sec', () => _adjustRest(15)),
          QuietButton(seconds == 0 ? 'Done' : 'Skip rest', _stopRest),
        ],
      ];
      if (seconds == null) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _restToggle(),
            Wrap(spacing: Space.sm, children: controls),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _restToggle(),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Space.sm,
            children: controls,
          ),
        ],
      );
    },
  );

  Widget _restToggle() => SwitchListTile.adaptive(
    dense: true,
    contentPadding: EdgeInsets.zero,
    title: const Text('Rest timer'),
    subtitle: Text(
      session.restEnabled ? 'On · auto-start after a completed set' : 'Off',
    ),
    value: session.restEnabled,
    onChanged: session.saving ? null : _setRestEnabled,
  );

  @override
  Widget build(BuildContext context) {
    final group = session.current;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Live workout'),
        leading: BackButton(
          onPressed: session.saving ? null : () => Navigator.pop(context),
        ),
        actions: [
          if (session.groups.isNotEmpty)
            IconButton(
              tooltip: 'Add exercise',
              onPressed: session.saving
                  ? null
                  : () => setState(() => _choosing = true),
              icon: const Icon(LucideIcons.plus),
            ),
        ],
      ),
      body: ValueListenableBuilder<int?>(
        valueListenable: _rest,
        builder: (context, seconds, _) => ScreenScroll(
          primary: true,
          children: [
            if (session.groups.isNotEmpty)
              Wrap(
                spacing: Space.sm,
                children: [
                  for (final (index, item) in session.groups.indexed)
                    ChoiceChip(
                      label: Text(item.exercise.name),
                      selected: index == session.activeGroup,
                      onSelected: (_) => session.selectExercise(index),
                    ),
                ],
              ),
            if (_choosing) _picker(),
            if (_reviewing && seconds == null) _reviewSummary(),
            if (!_choosing &&
                group != null &&
                seconds == null &&
                !_reviewing) ...[
              Text(group.exercise.name, style: context.type.headlineSmall),
              Text(
                group.exercise.measurement.label,
                style: context.type.bodySmall,
              ),
              const SizedBox(height: Space.md),
              _previousSetContext(group),
              const SizedBox(height: Space.sm),
              _activeSet(group),
              const SizedBox(height: Space.md),
              if (group.sets.length > 1)
                for (final (index, set) in group.sets.indexed)
                  if (!identical(set, group.active))
                    RowLink(
                      title: 'Set ${index + 1}',
                      subtitle: set.completed ? 'Completed' : 'Not started',
                      onTap: () {
                        group.activeIndex = index;
                        session.changed();
                      },
                    ),
              QuietButton(
                'Add next set',
                session.saving ? null : session.addSet,
                icon: LucideIcons.plus,
              ),
              TextField(
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Notes (optional)',
                ),
                onChanged: (value) => group.notes = value,
              ),
              const SizedBox(height: Space.sm),
              _restPanel(),
            ],
            if (!_choosing && group != null && seconds != null)
              _restStage(group, seconds),
            if (session.error != null && group == null)
              FormProblem(session.error),
          ],
        ),
      ),
      bottomNavigationBar: ActionFooter(
        label: _reviewing ? 'Finish workout' : 'Review workout',
        busy: session.saving,
        busyLabel: 'Saving…',
        onPressed: session.hasCompleted ? _finish : null,
        secondary: _reviewing
            ? QuietButton(
                'Back to workout',
                () => setState(() => _reviewing = false),
              )
            : null,
      ),
    );
  }
}
